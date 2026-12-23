<img src="assets/icon.png" width="96" height="96" alt="">

# Quayside

A native macOS app that shows the web servers your coding agents are running: which port, which branch and worktree, and which pages their changes affect. You can open or kill each server, and manage Docker and Colima containers in the same window.

Agents announce their servers through a small MCP server that ships inside the app.

## Build

Needs macOS 15 and Xcode 26 or later. There are no third-party dependencies.

```sh
scripts/build-app.sh            # builds "build/Quayside.app"
scripts/build-app.sh --install  # also copies it to /Applications
swift test
```

## Connect agents

Install the app first, because these commands point at the helper inside it. The app's "Connect agents" page shows them with the right path.

```sh
claude mcp add --scope user port-manager -- '/Applications/Quayside.app/Contents/MacOS/portmanager-mcp'
codex mcp add port-manager -- '/Applications/Quayside.app/Contents/MacOS/portmanager-mcp'
```

| Tool | What it does |
| --- | --- |
| `register_server` | Adds or updates a server: `url`, `worktree`, and optionally `name`, `summary` and `pages` (each a `path` with a `note`) |
| `list_servers` | Lists registered servers, so agents can avoid ports in use |
| `unregister_server` | Removes a server from the list without stopping it |

The MCP server also tells agents to register after starting a server. If one forgets, its server still appears under "Not registered" as long as it runs from a git checkout.

## Watch mode

Turn on the eye button on the "Servers" page to list every web server on ports 3000–8999 under "Not registered", whether or not it runs from a git checkout. Each new process on those ports gets one small HTTP request (`OPTIONS *`, retried a few times if there is no answer), so databases and other services stay off the list. Installed apps and forwarded container ports are left out. The setting is remembered and is off by default.

## How it works

- `Sources/PortKit` holds the logic, `Sources/PortManager` the SwiftUI app, `Sources/portmanager-mcp` the stdio MCP server. The app was first called Port Manager, and these internal names and the `port-manager` MCP name still say so.
- `assets/AppIcon.icon` is the icon. Edit it in Icon Composer; the build script compiles it.
- Registrations live in `~/Library/Application Support/PortManager/registry.json`, so agents can register while the app is closed. Set `PORTMANAGER_REGISTRY` to use another file.
- The branch is read live from the worktree. If a different project takes over a port, the app says so and won't offer to kill it as the registered server.
- Kill stops the process on the port, its children, and the runner that started it (`npm run dev`, `nodemon` and similar), so it doesn't restart. It sends SIGTERM first and SIGKILL after three seconds. It leaves the agent, terminal or editor above alone, and never kills the processes that forward container ports.
- Containers are read through the `docker` and `colima` command-line tools: every running Colima profile plus the active Docker context.
