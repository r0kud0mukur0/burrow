export APP_BURROW_CHAT_POSTGRES_PASSWORD="$(derive_entropy "${app_entropy_identifier}-postgres")"
export APP_BURROW_CHAT_DATABASE_PASSWORD="$(derive_entropy "${app_entropy_identifier}-database")"
export APP_BURROW_CHAT_DATA="${EXPORTS_APP_DATA_DIR:-${EXPORTS_APP_DIR}/data}"
# OpenShell's host-network listener binds only to Docker's bridge, not the LAN.
# Read-only discovery; lifecycle mutations are confined to the pre-start hook.
export APP_BURROW_CHAT_GATEWAY_IP="$(docker network inspect bridge --format '{{(index .IPAM.Config 0).Gateway}}')"
