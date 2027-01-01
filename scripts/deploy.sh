
#!/usr/bin/env bash
set -euo pipefail

# GitHub Actions checkout directory
WORKSPACE="${GITHUB_WORKSPACE:-$(pwd)}"

# Existing local deployment configuration directory
PROJECT_DIR="/c/laragon/www/ProjectBackups/mini-ecommerce-doc-cicd/mini-ecommerce"

# Deployment files
COMPOSE="$WORKSPACE/compose.blue-green.yaml"
ENV_FILE="$WORKSPACE/.env.deploy"
NGINX_CONFIG="$PROJECT_DIR/nginx/default.conf"

cd "$WORKSPACE"

# Validate image tag
if [ -z "${1:-}" ]; then
    echo "Usage: bash scripts/deploy.sh <image-tag>"
    exit 1
fi

TAG="$1"
IMAGE="ghcr.io/awdhesh1234/cicdecommerce:$TAG"

# Validate required files
if [ ! -f "$ENV_FILE" ]; then
    echo "Error: .env.deploy not found at $ENV_FILE"
    exit 1
fi

if [ ! -f "$COMPOSE" ]; then
    echo "Error: compose.blue-green.yaml not found."
    exit 1
fi

if [ ! -f "$NGINX_CONFIG" ]; then
    echo "Error: Nginx configuration not found at $NGINX_CONFIG"
    exit 1
fi

# Validate deployment variables
if ! grep -q "^BLUE_IMAGE=" "$ENV_FILE" || \
   ! grep -q "^GREEN_IMAGE=" "$ENV_FILE" || \
   ! grep -q "^QUEUE_IMAGE=" "$ENV_FILE"; then
    echo "Error: .env.deploy must contain BLUE_IMAGE, GREEN_IMAGE and QUEUE_IMAGE."
    exit 1
fi

COMPOSE_CMD=(
    podman compose
    --project-name mini-ecommerce
    --project-directory "$PROJECT_DIR"
    --env-file "$ENV_FILE"
    -f "$COMPOSE"
)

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

echo "Active slot: $ACTIVE"
echo "Target slot: $TARGET"
echo "Image: $IMAGE"

# Update only inactive slot image
sed -i "s|^${IMAGE_VAR}=.*|${IMAGE_VAR}=${IMAGE}|" "$ENV_FILE"

# Start inactive slot
"${COMPOSE_CMD[@]}" up -d "$TARGET"

# Health check
echo "Checking $TARGET..."

if ! curl --fail --silent --show-error "http://localhost:${PORT}/version"; then
    echo "Health check failed. Keeping $ACTIVE active."
    exit 1
fi

# Back up Nginx configuration
cp "$NGINX_CONFIG" "${NGINX_CONFIG}.backup"

# Switch upstream
if [ "$TARGET" = "blue" ]; then
    sed -i 's|proxy_pass http://green;|proxy_pass http://blue;|' "$NGINX_CONFIG"
else
    sed -i 's|proxy_pass http://blue;|proxy_pass http://green;|' "$NGINX_CONFIG"
fi

# Validate Nginx
if ! "${COMPOSE_CMD[@]}" exec -T nginx nginx -t; then
    cp "${NGINX_CONFIG}.backup" "$NGINX_CONFIG"
    echo "Nginx validation failed. Previous configuration restored."
    exit 1
fi

# Reload Nginx
if ! "${COMPOSE_CMD[@]}" exec -T nginx nginx -s reload; then
    cp "${NGINX_CONFIG}.backup" "$NGINX_CONFIG"
    "${COMPOSE_CMD[@]}" exec -T nginx nginx -s reload || true
    echo "Nginx reload failed. Previous configuration restored."
    exit 1
fi

# Update queue worker image
sed -i "s|^QUEUE_IMAGE=.*|QUEUE_IMAGE=${IMAGE}|" "$ENV_FILE"

# Recreate queue worker
"${COMPOSE_CMD[@]}" up -d --no-deps queue

echo "Deployment successful!"
echo "Active slot: $TARGET"
echo "Deployed image: $IMAGE"
