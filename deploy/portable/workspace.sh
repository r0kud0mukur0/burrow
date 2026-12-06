#!/bin/sh
set -eu
umask 077
mkdir -p /sandbox/home /sandbox/workspace /sandbox/home/.cargo
mkdir -p /sandbox/home/.local/share/burrow/whisper
if [ ! -e /sandbox/home/.local/share/burrow/whisper/ggml-base.bin ]; then
  ln -s /opt/burrow/whisper/ggml-base.bin /sandbox/home/.local/share/burrow/whisper/ggml-base.bin
fi
mkdir -p /sandbox/home/.rustup/toolchains
for toolchain in /usr/local/rustup/toolchains/*; do
  target="/sandbox/home/.rustup/toolchains/$(basename "$toolchain")"
  if [ ! -e "$target" ]; then ln -s "$toolchain" "$target"; fi
done
if [ ! -f /sandbox/home/.rustup/settings.toml ]; then cp /usr/local/rustup/settings.toml /sandbox/home/.rustup/settings.toml; fi
# A project may install its own toolchains under its persisted home directory.
if [ ! -f /sandbox/home/.profile ]; then
  printf '%s\n' 'export PATH="$HOME/.local/bin:$HOME/.cargo/bin:/usr/local/cargo/bin:/usr/lib/postgresql/18/bin:$PATH"' > /sandbox/home/.profile
fi
# Local, disposable development database. No published port and no host service.
PGDATA=/sandbox/workspace/.services/postgres18
export PATH="/usr/lib/postgresql/18/bin:$PATH"
mkdir -p /sandbox/workspace/.services
if [ ! -f "$PGDATA/PG_VERSION" ]; then initdb -D "$PGDATA" --username=postgres --auth=trust --no-locale >/dev/null; fi
if [ "$(cat "$PGDATA/PG_VERSION")" != 18 ]; then echo 'Development database needs PostgreSQL migration; refusing to replace it.' >&2; exit 1; fi
if ! pg_ctl -D "$PGDATA" status >/dev/null 2>&1; then
  pg_ctl -D "$PGDATA" -l /sandbox/workspace/.services/postgres18.log -o '-h 127.0.0.1 -p 55432 -k /tmp' -w start
fi
exec sleep infinity
