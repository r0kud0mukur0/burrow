# Optional local inference gateway

This Rust service authenticates requests to a separately managed inference
engine. It is not part of the Docker/OpenShell installer and does not load or
switch model weights. Keep the inference engine on loopback and allow only
trusted callers to reach this gateway.

Build and test with `cargo test --locked` and `cargo build --release --locked`
from this directory. Run `target/release/inference-gateway /path/to/gateway.toml`.
The key file contains one bearer token per line; blank lines and `#` comments
are ignored. Keep the configuration and key file private.

```toml
listen = "127.0.0.1:8080"
upstream = "http://127.0.0.1:8000"
upstream_model = "deepseek-v4.1-flash"
alias = "deepseek-deep"
keys_file = "/path/to/private/gateway-keys"
follow_active_model = true

[[efforts]]
name = "deepseek-instant"
reasoning_effort = "none"

[[efforts]]
name = "deepseek-deep"
reasoning_effort = "high"
```

Enable `follow_active_model` only for a single-model engine whose `/v1/models`
reports the loaded model and which accepts requests with no `model` field,
resolving them when execution starts. The custom ds4-rs engine supports this.
The default is false for compatibility with fixed-model engines.

In this mode, model names and health follow the live engine. Existing public
aliases (including `deepseek-*`) remain compatible reasoning-level selectors;
they do not pin DeepSeek. Burrow displays the active model's name in the Local
group. Context limits are reported only if the engine supplies them, rather
than using a potentially stale configured value.

The engine admin controls switching. Jobs queued behind a switch use the model
active when execution starts, and responses carry that model's identity. The
gateway never sends a switch command. Streaming requests retain keepalives
while waiting. Burrow's cloud-to-local fallback uses this same active model.

Configure Burrow's `ENGINE_BASE_URL` to the gateway's `/v1` URL and provide its
key using `ENGINE_API_KEY` or a mounted `ENGINE_KEY_FILE`.
