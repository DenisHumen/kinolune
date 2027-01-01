// SPDX-License-Identifier: MPL-2.0

package files

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"time"
)

// ErrUnavailable: the helper does not answer.
var ErrUnavailable = errors.New("the files helper is unavailable")

// Refused is an answer of the helper with a code for people.
type Refused struct{ Reply Reply }

func (r *Refused) Error() string { return r.Reply.Error }

// Asker is the daemon's side of the helper.
type Asker interface {
	// Ask for req. body is sent after it; tell gets the progress. The bytes
	// after the answer are read from the stream, which the caller closes.
	Ask(ctx context.Context, req Request, body io.Reader, tell func(Progress)) (Reply, io.ReadCloser, error)
}

// Client of the helper's socket.
type Client struct{ Socket string }

type stream struct {
	*bufio.Reader
	conn net.Conn
	stop func() bool
}

func (s stream) Close() error { s.stop(); return s.conn.Close() }

// Ask see Asker.
func (c *Client) Ask(ctx context.Context, req Request, body io.Reader, tell func(Progress)) (Reply, io.ReadCloser, error) {
	conn, err := (&net.Dialer{Timeout: 10 * time.Second}).DialContext(ctx, "unix", c.Socket)
	if err != nil {
		return Reply{}, nil, fmt.Errorf("%w: %v", ErrUnavailable, err)
	}
	s := stream{Reader: bufio.NewReaderSize(conn, 256<<10), conn: conn, stop: context.AfterFunc(ctx, func() { conn.Close() })}
	b, _ := json.Marshal(req)
	if _, err := conn.Write(append(b, '\n')); err != nil {
		s.Close()
		return Reply{}, nil, fmt.Errorf("%w: %v", ErrUnavailable, err)
	}
	if body != nil {
		// Not waited for: the helper may refuse before the end of it. When the
		// person goes away in the middle, so does the connection, and what has
		// arrived stays.
		go func() {
			if _, err := io.Copy(conn, body); err != nil {
				if u, ok := conn.(*net.UnixConn); ok {
					_ = u.CloseWrite()
				}
			}
		}()
	}
	for {
		line, err := readLine(s.Reader, 64<<20)
		if err != nil {
			s.Close()
			return Reply{}, nil, fmt.Errorf("%w: %v", ErrUnavailable, err)
		}
		var r Reply
		if err := json.Unmarshal(line, &r); err != nil {
			s.Close()
			return Reply{}, nil, fmt.Errorf("%w: %v", ErrUnavailable, err)
		}
		switch {
		case r.Progress != nil:
			if tell != nil {
				tell(*r.Progress)
			}
		case r.Error != "":
			s.Close()
			return r, nil, &Refused{r}
		default:
			return r, s, nil
		}
	}
}
