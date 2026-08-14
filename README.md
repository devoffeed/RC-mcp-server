# studio_mcp_daemon

HTTP bridge for driving Roblox Studio from scripts (PowerShell, Python, etc.).

It talks to a Roblox Studio MCP proxy binary (`StudioMCP.exe`) over its stdio JSON-RPC interface and exposes a set of small HTTP services on `127.0.0.1`. The proxy process is spawned automatically and restarted if it disconnects.

## Why

Editing Roblox games from an agent/script usually means fighting with MCP over a chat interface. This daemon turns that into simple HTTP calls you can issue from any language:

```powershell
# Run Luau code on the client during a test session
$b = @{ code = 'print(game.Players.LocalPlayer.Name)'; datamodel_type = 'Client' } | ConvertTo-Json
Invoke-RestMethod http://127.0.0.1:43903/execute -Method Post -Body $b -ContentType 'application/json'

# Start / stop the game
Invoke-RestMethod http://127.0.0.1:43902/start -Method Post -Body '{}' -ContentType 'application/json'
Invoke-RestMethod http://127.0.0.1:43902/stop  -Method Post -Body '{}' -ContentType 'application/json'
```

## Prerequisites

- Windows + Roblox Studio with a Roblox Studio MCP proxy binary named `StudioMCP.exe` installed into a version folder under `%LOCALAPPDATA%\Roblox\Versions\version-*\`.
- Go 1.20+ to build (or just download a release).

## Configuration

The proxy path is resolved in this order:

1. `-exe <path>` command-line flag
2. `STUDIO_MCP_EXE` environment variable
3. Auto-detect: newest `%LOCALAPPDATA%\Roblox\Versions\version-*\StudioMCP.exe`

## Build & run

```powershell
go build -o studio_mcp_daemon.exe .
.\studio_mcp_daemon.exe
```

Run with `-h` to see flags. Point a browser at `http://127.0.0.1:43900/` for the full endpoint reference.

The code is split across three files (one `main` package, one binary):

| File          | Contents                                                          |
|---------------|-------------------------------------------------------------------|
| `main.go`     | entry point, flags, proxy auto-detection (`-exe` / `STUDIO_MCP_EXE`) |
| `core.go`     | daemon core: JSON-RPC plumbing, proxy spawn/manager, keepalive    |
| `goroutines.go` | all five HTTP service goroutines (43900–43904)                    |

## Ports

| Port  | Service   | Purpose                                                                 |
|-------|-----------|-------------------------------------------------------------------------|
| 43900 | rpc       | Any MCP tool: `execute_luau` (Edit mode only), `get_studio_state`, `get_console_output`, `inspect_instance`, ... |
| 43901 | scripts   | Read / edit scripts inside the game (`/read`, `/edit`)                  |
| 43902 | play      | Start / stop Play mode (`/start`, `/stop`, `/call`)                     |
| 43903 | luau      | Execute Luau in any mode: `Edit` / `Client` / `Server`                  |
| 43904 | console   | Tail / grep / incremental-read over the Studio output log               |

Every port serves `GET /` and `GET /help` with the same documentation.

## Included game scripts

`scripts/` contains Luau scripts used to build game content from an agent, pushed into Studio via the daemon:

- `hammer_v2.lua` — "Hammer" building tool: block panel, ghost preview with rotation arrow, R/T rotate & flip, mobile buttons.
- `remover.lua` — "Remover" tool: hovers highlight build pieces and removes them with a click.
- `create_hammer.lua`, `fix_hammer.lua`, `fix_hammer2.lua` — earlier iterations / patch history.

They are run inside Studio (through `execute_luau`) to build/patch `ServerStorage`, `StarterPack`, and the RemoteEvents used by the tools.

## How it works

- `manager` goroutine spawns the proxy and reads JSON-RPC responses from its stdout; it restarts the proxy if the process dies.
- `keepalive` re-selects the active Studio instance after (re)connects.
- Each HTTP service maps to one or two MCP tool calls and answers with a compact JSON body: `{"result": "...", "error": ""}`.

## License

Apache License 2.0 — see [LICENSE](LICENSE).
