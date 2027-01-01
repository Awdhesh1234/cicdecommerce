
#!/usr/bin/env bash
set -euo pipefail

COMPOSE="compose.blue-green.yaml"
ENV_FILE=".env.deploy"
NGINX_CONFIG="nginx/default.conf"

# Require an exact Git commit SHA
if [ -z "${1:-}" ]; then
    echo "Usage: bash scripts/deploy.sh <commit-sha>"
    exit 1
fi

SHA="$1"
IMAGE="mini-ecommerce:$SHA"

if ! git cat-file -e "$SHA^{commit}" 2>/dev/null; then
    echo "Error: Git commit does not exist: $SHA"
    exit 1
fi

# Detect active and inactive slots
if grep -q "proxy_pass http://blue;" "$NGINX_CONFIG"; then
    ACTIVE="blue"
    TARGET="green"
    PORT="8002"
    IMAGE_VAR="GREEN_IMAGE"
else
    ACTIVE="green"
    TARGET="blue"
    PORT="8001"
    IMAGE_VAR="BLUE_IMAGE"
fi

echo "Active: $ACTIVE"
echo "Target: $TARGET"
echo "New image: $IMAGE"

# Build the exact commit-tagged image
git archive "$SHA" | podman build -t "$IMAGE" -

# Update only the inactive slot's image reference
if grep -q "^${IMAGE_VAR}=" "$ENV_FILE"; then
    sed -i "s|^${IMAGE_VAR}=.*|${IMAGE_VAR}=${IMAGE}|" "$ENV_FILE"
else
    echo "${IMAGE_VAR}=${IMAGE}" >> "$ENV_FILE"
fi

# Start the inactive slot with the new image
podman compose --env-file "$ENV_FILE" -f "$COMPOSE" up -d "$TARGET"

# Health check
echo "Checking $TARGET..."

if ! curl --fail --silent "http://localhost:${PORT}/version"; then
    echo "Health check failed. Keeping $ACTIVE active."
    exit 1
fi

# Update Nginx configuration
cp "$NGINX_CONFIG" "${NGINX_CONFIG}.backup"

if [ "$TARGET" = "blue" ]; then
    sed -i 's/proxy_pass http:\/\/green;/proxy_pass http:\/\/blue;/' "$NGINX_CONFIG"
else
    sed -i 's/proxy_pass http:\/\/blue;/proxy_pass http:\/\/green;/' "$NGINX_CONFIG"
fi

# Validate Nginx before switching traffic
if ! podman compose --env-file "$ENV_FILE" -f "$COMPOSE" exec -T nginx nginx -t; then
    cp "${NGINX_CONFIG}.backup" "$NGINX_CONFIG"
    echo "Nginx validation failed. Previous configuration restored."
    exit 1
fi

# Switch traffic
podman compose --env-file "$ENV_FILE" -f "$COMPOSE" exec -T nginx nginx -s reload

echo "Deployment successful!"
echo "Active slot: $TARGET"
echo "Deployed image: $IMAGE"
