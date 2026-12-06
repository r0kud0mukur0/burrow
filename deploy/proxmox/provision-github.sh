#!/bin/sh
# Run as root in the sandbox template and existing sandboxes. Use the configured
# egress proxy (or supply verified packages offline) on restricted networks.
set -eu
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y --no-install-recommends git gh tmux python3 ca-certificates
