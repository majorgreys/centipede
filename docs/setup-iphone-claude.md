# Connecting iPhone / iPad Claude to centipede-mcp

`centipede-mcp` supports an HTTP+SSE transport so Claude on iOS can reach it
over your network. Stdio remains the default; HTTP mode is opt-in. This guide
uses [Tailscale](https://tailscale.com/) Serve for TLS and remote access as an
example; any TLS-terminating reverse proxy you trust works the same way.

---

## 1. Generate a token

```sh
openssl rand -hex 32
# e.g. a3f8b2c1d4e5f6a7b8c9d0e1f2a3b4c5d6e7f8a9b0c1d2e3f4a5b6c7d8e9f0a1
```

Add the token and a port to `~/.config/centipede/config.json`:

```json
{
  "coreHost": "<core-ip>:9330",
  "mcpHttpPort": 8443,
  "mcpAuthToken": "<your-token>"
}
```

---

## 2. Run centipede-mcp in HTTP mode

```sh
# Via env var
CENTIPEDE_MCP_HTTP=1 centipede-mcp

# Or via flag
centipede-mcp --http
```

If `mcpHttpPort` or `mcpAuthToken` is absent, the server prints an error
and exits non-zero.

---

## 3. Expose it (example: Tailscale Serve)

The server binds to `0.0.0.0:<mcpHttpPort>`. If you use Tailscale Serve to
add TLS termination (recommended for Claude):

```sh
# Terminate TLS on 443, forward to local HTTP port
tailscale serve --bg --https=443 http://localhost:8443

# Get your Tailscale URL
tailscale status --json | jq -r .Self.DNSName
# -> mymachine.your-tailnet.ts.net
```

The MCP endpoint is then:

```
https://mymachine.your-tailnet.ts.net/mcp
```

Without Tailscale Serve the endpoint is:

```
http://<tailscale-ip>:8443/mcp
```

---

## 4. Configure Claude on iPhone / iPad

1. Open Claude → **Settings** → **Connectors** → **Add custom MCP server**
2. **URL**: `https://mymachine.your-tailnet.ts.net/mcp`
   (or the raw `http://…` URL if not using Tailscale Serve)
3. **Bearer token**: paste the token from step 1
4. Tap **Save**

---

## 5. Verify

Ask Claude on your iPhone:

> What's playing right now?

Claude should call `now_playing` and return the current track.

---

## Notes

- The server creates one MCP session per client connection. Sessions expire
  after one hour of inactivity.
- `stdio` mode is completely unaffected; existing Claude Code / local usage
  continues to work without any config changes.
- Tailscale Serve provides valid TLS certificates automatically. Raw HTTP
  access works too but Claude may warn about insecure connections.
