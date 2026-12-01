# SPDX-License-Identifier: MPL-2.0
# Test image of the push relay prototype (SRV-023): the relay and, with
# --fake-gateway, the fake APNs/FCM. Only for tools/push-relay/test.sh;
# the binary is built on the host (`cargo build --release -p
# kinolune-push-relay`) and copied in.
FROM debian:trixie-slim
COPY kinolune-push-relay /usr/local/bin/kinolune-push-relay
USER 65534:65534
ENTRYPOINT ["/usr/local/bin/kinolune-push-relay"]
