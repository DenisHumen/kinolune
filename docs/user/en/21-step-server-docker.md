<!-- SPDX-License-Identifier: MPL-2.0 -->

# Step by step: the Kinolune server in Docker

One command sets the server up, and all your devices share one library. Not sure which way to take? Take this one. Docker is a program that keeps the server apart from the rest of the computer; if it is missing, the command installs it too.

**You need:** a computer with Linux that is always on (Ubuntu, Debian, Mint, Fedora, Arch) and its password. On a Mac start Docker Desktop first, and enter the address in the apps by hand.

## 1. Open the terminal

On the computer with the films press Ctrl+Alt+T.

![An empty terminal](../../screenshots/steps/en/terminal.svg)

**What appears:** a window for commands.

**If it didn't work.** Nothing opened? Find Terminal or Konsole among the apps of the computer.

## 2. Paste the command

Copy the command, press Ctrl+Shift+V in the terminal, then Enter.

```bash
curl -fsSL https://kinolune.com/install.sh | sh -s -- --docker
```

![The command in the terminal](../../screenshots/steps/en/docker-paste.svg)

**What appears:** a few lines: the command says what it will do. Nothing is installed yet.

**If it didn't work.** The terminal doesn't know "curl"? Install the package curl, on Ubuntu with `sudo apt install curl`, and paste the command again. It doesn't find the package? First `sudo apt update`.

## 3. Agree: press Enter

If it wants a password, type the one of your computer: the letters stay hidden. The server only reads your films, and only your home network can connect to it.

![The question at the end of the lines](../../screenshots/steps/en/docker-ask.svg)

**What appears:** lines that begin with `==>`. It takes a few minutes.

**If it didn't work.** It stopped? Its last lines say what to do. The command can be run again as often as you like.

## 4. Don't close the window

At the end an address and a setup code appear in it. You need them in the next steps; your numbers will differ.

![The addresses and the setup code at the end](../../screenshots/steps/en/docker-done.svg)

**What appears:** a QR code and the line "Setup code:".

**If it didn't work.** Lost the code? Paste the same command again: it shows the code once more and deletes nothing.

## 5. Open the address

On the same computer the page often opens by itself. If not, open `http://localhost:8487`. On a phone open the second address from the terminal. Press "Continue": the browser warns once, and the page tells what to press.

![The first page of the server](../../screenshots/steps/en/web-secure.webp)

**What appears:** "Create your account".

**If it didn't work.** The phone doesn't open `localhost`? That address works on the server's computer only, take the second one. The second one doesn't open either? See ["The app does not see the server"](24-step-not-found.md).

## 6. Make up a name and a password

On another device the page also asks for the setup code from the terminal. Then press "Continue".

![The page "Create your account"](../../screenshots/steps/en/web-account.webp)

**What appears:** "Where are your films?" and a list of folders.

**If it didn't work.** "The setup code does not match"? Check the letters, or show the code again: the terminal has the line "To show it again" with a command.

## 7. Choose the folder with the films

Your home folder and its "Videos" are at the top of the list; the other disks are under "Whole computer". Open the folder with the films and press "Add …".

![The folder "Films" and the button to add it](../../screenshots/steps/en/web-folder.webp)

**What appears:** "Added" on the button, and the folder below it. Then press "Find films".

**If it didn't work.** A lock on the folder means that the server is not allowed to read it. Press the folder and run the command it shows in the terminal.

## 8. Open Kinolune on the TV or the phone

It finds the server by itself. Sign in with the same name and password. On a phone you can point the camera at the QR code from the page.

![The page "Connect your devices" with the QR code](../../screenshots/steps/en/web-devices.webp)

**What appears:** your films on Home.

**If it didn't work.** The server isn't there? Go through ["The app does not see the server"](24-step-not-found.md).

## Without the browser

Steps 5–7 can be done in the app instead: open Kinolune in the same network and press "Set up" at the server it has found. Enter the code, a name and a password, and choose the folder on the same page.

![The setup of a new server in the app](../../screenshots/steps/en/app-server.webp)

## Later

- **Another folder or one more person:** open the page of the server again.
- **Update:** paste the same command once more. If the new version doesn't start, the previous one comes back with your data.
- **Remove, but keep the library:** the same command with ` --uninstall` at the end:

  ```bash
  curl -fsSL https://kinolune.com/install.sh | sh -s -- --docker --uninstall
  ```

- **Remove everything:** ` --uninstall --purge` at the end. Your films stay.
- **What the server writes:** `sudo docker logs kinolune-server`.

More about the server: ["Your own server"](13-server.md).
