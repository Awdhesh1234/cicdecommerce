
#!/usr/bin/env bash
set -Eeuo pipefail

# GitHub Actions checkout directory
WORKSPACE="${GITHUB_WORKSPACE:-$(pwd)}"

# Persistent deployment directory on the Windows runner
DEPLOY_DIR="/c/ecommerce-deploy"

COMPOSE_FILE="$WORKSPACE/compose.blue-green.yaml"
ENV_FILE="$DEPLOY_DIR/.env.deploy"
DOCKER_ENV_FILE="$DEPLOY_DIR/.env.docker"
NGINX_CONFIG="$DEPLOY_DIR/nginx/default.conf"

# Validate required files
for FILE in "$COMPOSE_FILE" "$ENV_FILE" "$DOCKER_ENV_FILE" "$NGINX_CONFIG"; do
    if [ ! -f "$FILE" ]; then
        echo "ERROR: Required file not found: $FILE"
        exit 1
    fi
done

if [ -z "${1:-}" ]; then
    echo "Usage: bash scripts/deploy.sh <image-tag>"
    exit 1
fi

TAG="$1"
IMAGE="ghcr.io/awdhesh1234/cicdecommerce:$TAG"

# Validate deployment variables
for VARIABLE in BLUE_IMAGE GREEN_IMAGE QUEUE_IMAGE; do
    if ! grep -q "^${VARIABLE}=" "$ENV_FILE"; then
        echo "ERROR: $VARIABLE is missing from .env.deploy"
        exit 1
    fi
done

# Compose always uses the persistent deployment directory
COMPOSE_CMD=(
    podman compose
    --project-name mini-ecommerce
    --project-directory "$DEPLOY_DIR"
    --env-file "$ENV_FILE"
    -f "$COMPOSE_FILE"
)

# Determine currently active slot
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

echo "=================================="
echo "Active slot: $ACTIVE"
echo "Target slot: $TARGET"
echo "New image: $IMAGE"
echo "=================================="

# Back up deployment configuration
cp "$ENV_FILE" "$ENV_FILE.backup"
cp "$NGINX_CONFIG" "$NGINX_CONFIG.backup"

rollback() {
    echo "Deployment failed. Restoring previous configuration..."

    cp "$ENV_FILE.backup" "$ENV_FILE"
    cp "$NGINX_CONFIG.backup" "$NGINX_CONFIG"

    "${COMPOSE_CMD[@]}" exec -T nginx nginx -t &&
        "${COMPOSE_CMD[@]}" exec -T nginx nginx -s reload || true

    echo "Rollback configuration restored."
}

# Update only the inactive slot image
sed -i "s|^${IMAGE_VAR}=.*|${IMAGE_VAR}=${IMAGE}|" "$ENV_FILE"

# Start the inactive slot
"${COMPOSE_CMD[@]}" pull "$TARGET"
"${COMPOSE_CMD[@]}" up -d --no-deps "$TARGET"

# Health check
echo "Checking $TARGET..."

HEALTHY=false

for ATTEMPT in {1..30}; do
    if curl --fail --silent "http://127.0.0.1:${PORT}/version"; then
        HEALTHY=true
        break
    fi

    echo "Health check attempt $ATTEMPT/30..."
    sleep 5
done

if [ "$HEALTHY" != true ]; then
    echo "ERROR: $TARGET health check failed."
    rollback
    exit 1
fi

echo "Inactive slot is healthy."

# Switch Nginx upstream. Write in place: "sed -i" replaces the file, which
# can leave the container's single-file bind mount on the old version.
sed "s|proxy_pass http://${ACTIVE};|proxy_pass http://${TARGET};|" \
    "$NGINX_CONFIG.backup" > "$NGINX_CONFIG"

# Recreates Nginx only if its definition changed, e.g. it was started from
# another directory and is not mounting $NGINX_CONFIG
if ! "${COMPOSE_CMD[@]}" up -d --no-deps nginx; then
    rollback
    exit 1
fi

# Validate Nginx configuration
if ! "${COMPOSE_CMD[@]}" exec -T nginx nginx -t; then
    rollback
    exit 1
fi

# Reload Nginx
if ! "${COMPOSE_CMD[@]}" exec -T nginx nginx -s reload; then
    rollback
    exit 1
fi

# Update queue worker image after traffic switch
sed -i "s|^QUEUE_IMAGE=.*|QUEUE_IMAGE=${IMAGE}|" "$ENV_FILE"

if ! "${COMPOSE_CMD[@]}" up -d --no-deps queue; then
    echo "WARNING: Traffic switched, but queue worker update failed."
    exit 1
fi

echo "=================================="
echo "DEPLOYMENT SUCCESSFUL"
echo "Active slot: $TARGET"
echo "Image: $IMAGE"
echo "=================================="
