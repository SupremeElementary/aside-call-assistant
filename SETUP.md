# Setup guide

Three parts, about 15 minutes in total. Do them in order.

## 1. Put the code on GitHub (2 minutes)

1. Go to [github.com/new](https://github.com/new).
2. Repository name: `aside-call-assistant`. Choose **Private**. Leave every checkbox empty (no README, no .gitignore, no license), because the code already has them.
3. Press **Create repository**.
4. In the Claude project, open Project settings, go to Repositories, and add `SupremeElementary/aside-call-assistant`.
5. Tell Claude in the project "the repo is ready". Claude pushes the code. Each push starts an automatic build on one of GitHub's Macs, which is how compile errors get found and fixed before you touch anything.

## 2. Get a Claude API key (5 minutes)

The app pays per question through the Claude API. This is a separate account from a claude.ai subscription.

1. Go to [platform.claude.com](https://platform.claude.com) and sign in or create an account.
2. Open **Billing** and add credit. $5 covers roughly 100 questions on the default model.
3. Open **API keys**, press **Create key**, name it `Aside`, and copy the key. It starts with `sk-ant-` and is shown only once.
4. Keep it in your password manager until step 3 below. Never paste it into a file in this repository or into a chat.

## 3. Build and first run on your Mac (10 minutes)

You need macOS 26 or later on Apple silicon. Check under Apple menu > About This Mac.

1. Open the **Terminal** app.
2. Install Apple's developer tools. A window appears; press Install and wait. Skip this if Xcode is already installed.
   ```bash
   xcode-select --install
   ```
3. Download and build. The first line asks you to sign in to GitHub because the repository is private.
   ```bash
   git clone https://github.com/SupremeElementary/aside-call-assistant.git
   cd aside-call-assistant
   ./build.sh
   ```
4. The app opens with a Settings sheet. Paste the API key and press Save.
5. Put on headphones, start any video with speech in a browser, and press **Start listening**.
6. macOS asks for **Microphone** and then **System Audio Recording** access. Allow both. The first start also downloads Apple's speech model, which can take a minute.
7. Open the Transcript tab. You should see the video's words under **Them** and your own under **Me**.
8. Type "what are they talking about?" in the box at the bottom. An answer should stream in within a few seconds.
9. Press **Stop**. Notes appear in the Notes tab, and the file is in Documents > Aside.

## If something goes wrong

| What you see | What to do |
|---|---|
| The build prints errors | Copy the whole Terminal output to Claude in the project. This is expected on the first build. |
| "Aside can't be opened" | Right-click `build/Aside.app`, choose Open, then Open again. |
| No **Them** text | System Settings > Privacy & Security > Screen & System Audio Recording > turn on Aside under System Audio Recording Only, then quit and reopen the app. |
| No **Me** text | System Settings > Privacy & Security > Microphone > turn on Aside. |
| Their words appear twice | You are on speakers. Use headphones. |
| "Claude API error 401" | The key is wrong. Open Settings (gear icon) and paste it again. |
| "Claude API error 400" mentioning credit | Add credit under Billing at platform.claude.com. |
| Permission prompts come back after a rebuild | Normal. Each build counts as a new app to macOS. |

## Updating later

```bash
cd aside-call-assistant
git pull
./build.sh
```
