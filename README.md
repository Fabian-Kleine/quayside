<p align="center">
  <img src="assets/icon.png" alt="Quayside icon" width="96" height="96">
</p>

<h1 align="center">Quayside</h1>

A native macOS app that shows the web servers your coding agents are running: which port,
which branch and worktree, and which pages their changes affect. You can open or kill each
server, and manage Docker and Colima containers in the same window.

With several agents working in several worktrees, `localhost:3000` and `localhost:3001` say
nothing about which change you are looking at. Quayside puts that next to the port.

## Why agents register their servers

The process table shows which process holds a port and the folder it runs in, but not what the
agent changed or which pages are worth opening. Only the agent knows that, so it announces its
servers through a small MCP server that ships inside the app.

The MCP server also tells agents to register after starting a server. If one forgets, its
server still appears under **Not registered** as long as it runs from a git checkout.

## Install

You need macOS 15 or later; on macOS 26 and later the app uses Liquid Glass. Download `Quayside.zip` from the
[latest release](https://github.com/Fabian-Kleine/quayside/releases/latest), unzip it and move
Quayside to your Applications folder. It runs on Apple silicon and Intel, but has not been
tested on an Intel Mac.

The app is not notarized, so macOS will probably block the first launch. If it does, run this
once:

```sh
xattr -dr com.apple.quarantine /Applications/Quayside.app
```

### Build it yourself

This needs Xcode 26 or later. There are no third-party dependencies.

```sh
git clone https://github.com/Fabian-Kleine/quayside.git
cd quayside
scripts/build-app.sh --install
```

This builds `Quayside.app` and copies it to `/Applications`, replacing any older copy there.
To update, pull and run the script again.

## Connect agents

Install the app first, because these commands point at the helper inside it. The app's
**Connect agents** page shows them with the right path.

Claude Code:

```sh
claude mcp add --scope user port-manager -- '/Applications/Quayside.app/Contents/MacOS/portmanager-mcp'
```

Codex:

```sh
codex mcp add port-manager -- '/Applications/Quayside.app/Contents/MacOS/portmanager-mcp'
```

For other agents, add this to their MCP configuration file:

```json
{
  "mcpServers": {
    "port-manager": { "command": "/Applications/Quayside.app/Contents/MacOS/portmanager-mcp" }
  }
}
```

## Features

* **Servers by project**, each with its port, live branch, worktree, a summary of the change
  and links to the affected pages.
* **Kill that sticks.** Stops the server together with the runner that would restart it.
* **Unregistered servers.** Finds servers running from a git checkout that no agent announced.
* **Watch mode** lists every web server on the usual dev ports, git checkout or not.
* **Containers** grouped by Compose project, with ports, CPU and memory use, the last 500 log
  lines, and start, stop and restart.
* **Colima profiles** can be started and stopped from the same page.
* **Menu bar item** with the number of running servers and quick links to their pages.

## Watch mode

Turn on the eye button on the **Servers** page to list every web server on ports 3000–8999
under **Not registered**, whether or not it runs from a git checkout. The setting is remembered
and is off by default.

Each new process on those ports gets one small HTTP request (`OPTIONS *`, retried a few times
if there is no answer), so databases and other services stay off the list. Installed apps and
forwarded container ports are left out.

## MCP tools

| Tool | What it does |
| --- | --- |
| `register_server` | Adds a server, or updates the one on the same port |
| `list_servers` | Lists registered servers, so agents can avoid ports in use |
| `unregister_server` | Removes the server on a `port` from the list without stopping it |

`register_server` takes:

| Parameter | Values |
| --- | --- |
| `url` | Address of the server, including the port. Required |
| `worktree` | Absolute path of the worktree or project folder it runs from. Required |
| `name` | Short name of the app. Defaults to the repository name |
| `summary` | One sentence on what changed |
| `pages` | The affected pages, each a `path` with an optional `note` on what to look at |

Registering the same port and worktree again keeps the details that are left out.

## How killing works

Kill stops the process on the port, its children, and the runner that started it
(`npm run dev`, `nodemon` and similar), so it doesn't restart. It sends SIGTERM first and
SIGKILL after three seconds.

* The agent, terminal or editor above the runner is left alone.
* Processes that forward container ports are never killed, since that would cut off every
  container. Stop the container instead.
* If a different project takes over a registered port, the app says so and won't offer to kill
  it as the registered server.

## How containers are found

Containers are read through the `docker` and `colima` command-line tools: every running Colima
profile that uses Docker, plus the active Docker context. That context covers Docker Desktop,
OrbStack and similar. Without these tools, the rest of the app works as usual.

## Files

Everything lives in `~/Library/Application Support/PortManager/`:

| File | Purpose |
| --- | --- |
| `registry.json` | The registered servers. Agents can register while the app is closed. |
| `registry.json.lock` | Lets several agents register at the same time. |

## Environment

| Variable | Default | Purpose |
| --- | --- | --- |
| `PORTMANAGER_REGISTRY` | `registry.json` in the folder above | Use another registry file. Set it for both the app and the MCP server. |

## Layout

| Folder | What it is |
| --- | --- |
| `Sources/PortKit/` | The logic: registry, process table, git, containers and the MCP protocol |
| `Sources/PortManager/` | The SwiftUI app |
| `Sources/portmanager-mcp/` | The stdio MCP server that agents start |
| `Tests/PortKitTests/` | Tests for `PortKit` |
| `assets/` | Icons: `AppIcon.icon` is the source, edited in Icon Composer and compiled by the build script |

The app was first called Port Manager. The internal names and the `port-manager` MCP name
still say so.

## Build

```sh
scripts/build-app.sh            # builds build/Quayside.app
scripts/build-app.sh --install  # also copies it to /Applications
scripts/build-app.sh --zip      # also packs build/Quayside.zip for a release
swift test
```

The app is built for Apple silicon and Intel, without local paths from the Mac that built it.

## License

[MIT](LICENSE)
