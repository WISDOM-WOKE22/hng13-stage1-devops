#!/usr/bin/env sh
# shellcheck shell=sh
# DevOps Stage 1 — Automated Deployment Script (POSIX sh)
# Author: <your name>
# Usage: ./deploy.sh [--cleanup]
#
# Features
# - Collects/validates inputs (repo, PAT, branch, SSH, app port)
# - Authenticated git clone/pull using temporary GIT_ASKPASS helper
# - Checks for Dockerfile/docker-compose.yml/docker-compose.yaml
# - SSH connectivity & remote environment prep (Docker, Compose, Nginx)
# - Idempotent deploy via rsync + docker compose OR docker build/run
# - Nginx reverse proxy (80 -> 127.0.0.1:<APP_PORT>)
# - Health checks, logging, exit codes, --cleanup to remove resources


set -eu
umask 022


###############################################################################
# Globals & logging
###############################################################################
SCRIPT_NAME=$(basename "$0")
START_TS=$(date +%Y%m%d_%H%M%S)
LOG_FILE="deploy_${START_TS}.log"
CLEANUP_ONLY=0


# Exit codes
E_INPUT=10
E_GIT=20
E_LOCAL=30
E_SSH=40
E_REMOTE=50
E_DEPLOY=60
E_NGINX=70


INFO() { printf "[INFO] %s\n" "$1" | tee -a "$LOG_FILE" ; }
WARN() { printf "[WARN] %s\n" "$1" | tee -a "$LOG_FILE" >&2 ; }
ERR() { printf "[ERR ] %s\n" "$1" | tee -a "$LOG_FILE" >&2 ; }


RUN() {
# Log and run a command locally with better error handling
printf "[RUN ] %s\n" "$*" | tee -a "$LOG_FILE"
# shellcheck disable=SC2068 # we are in POSIX sh; word splitting is intentional
if ! $@ >>"$LOG_FILE" 2>&1; then
    printf "[ERR ] Command failed: %s\n" "$*" | tee -a "$LOG_FILE" >&2
    return 1
fi
}


# Enhanced trap handling
cleanup_and_exit() {
    local exit_code=$1
    printf "\n"
    ERR "Script interrupted or failed"
    cleanup
    exit ${exit_code:-1}
}

trap 'cleanup_and_exit 130' INT
trap 'cleanup_and_exit 143' TERM
trap 'cleanup_and_exit 1' HUP


###############################################################################
# Helpers
###############################################################################
need_cmd() { command -v "$1" >/dev/null 2>&1 || { ERR "Missing command: $1"; exit $E_LOCAL; }; }


derive_repo_dir() {
# strip trailing .git and path, e.g. https://github.com/u/r.git -> r
b=${1##*/}
echo "${b%*.git}"
}


ask() {
prompt=$1
def=${2-}
timeout=${3:-300}  # 5 minute timeout by default
mask=${4:-false}   # New parameter for masked input

if [ -n "$def" ]; then
printf "%s [%s]: " "$prompt" "$def" >&2
else
printf "%s: " "$prompt" >&2
fi

# Check if we're in a non-interactive environment
if [ ! -t 0 ]; then
# Non-interactive mode - read from stdin
if ! read -r ans; then
printf "\n" >&2
ERR "Input interrupted or EOF reached"
exit $E_INPUT
fi
else
# Interactive mode - use timeout if available
if command -v timeout >/dev/null 2>&1; then
if [ "$mask" = "true" ]; then
# Masked input for sensitive data like PATs
if ! timeout "$timeout" read -rs ans; then
printf "\n" >&2
ERR "Input timeout after ${timeout} seconds"
exit $E_INPUT
fi
printf "\n" >&2  # Add newline after masked input
else
if ! timeout "$timeout" read -r ans; then
printf "\n" >&2
ERR "Input timeout after ${timeout} seconds"
exit $E_INPUT
fi
fi
else
# shellcheck disable=SC2039 # POSIX sh read -r is fine
if [ "$mask" = "true" ]; then
# Masked input for sensitive data like PATs
if ! read -rs ans; then
# Handle Ctrl+C or EOF
printf "\n" >&2
ERR "Input interrupted"
exit $E_INPUT
fi
printf "\n" >&2  # Add newline after masked input
else
if ! read -r ans; then
# Handle Ctrl+C or EOF
printf "\n" >&2
ERR "Input interrupted"
exit $E_INPUT
fi
fi
fi
fi

if [ -z "$ans" ]; then
ans=$def
fi
echo "$ans"
}


validate_port() {
case "$1" in
''|*[!0-9]*) return 1 ;;
*) [ "$1" -ge 1 ] && [ "$1" -le 65535 ] ;;
esac
}


###############################################################################
# Parse flags
###############################################################################
for arg in "$@"; do
case "$arg" in
--cleanup) CLEANUP_ONLY=1 ;;
-h|--help)
cat <<USAGE
$SCRIPT_NAME [--cleanup]
Automated deployment of a Dockerized app to a remote Linux server with Nginx.
USAGE
exit 0 ;;
*) WARN "Unknown argument: $arg" ;;
esac
done


###############################################################################
# Main functions
###############################################################################

# Create GIT_ASKPASS helper for PAT authentication
create_git_askpass() {
    cat > /tmp/git_askpass_$$ <<EOF
#!/bin/sh
echo "$GIT_PAT"
EOF
    chmod 755 /tmp/git_askpass_$$
    export GIT_ASKPASS="/tmp/git_askpass_$$"
}

# Cleanup function
cleanup() {
    if [ -f "/tmp/git_askpass_$$" ]; then
        rm -f /tmp/git_askpass_$$
    fi
    if [ -f "/tmp/ssh_key_$$" ]; then
        rm -f /tmp/ssh_key_$$
    fi
}

# Collect user inputs
collect_inputs() {
    INFO "Collecting deployment parameters..."
    
    # Validate Git Repository URL
    while true; do
        GIT_REPO=$(ask "Git Repository URL" "")
        if [ -z "$GIT_REPO" ]; then
            WARN "Repository URL is required. Please try again."
            continue
        fi
        # Basic URL validation
        if echo "$GIT_REPO" | grep -qE '^https?://.*\.git$|^git@.*:.*\.git$'; then
            break
        else
            WARN "Invalid repository URL format. Please use https://github.com/user/repo.git or git@github.com:user/repo.git"
        fi
    done
    
    # Validate Personal Access Token
    while true; do
        GIT_PAT=$(ask "Personal Access Token" "" 300 true)  # Use masked input
        if [ -z "$GIT_PAT" ]; then
            WARN "Personal Access Token is required. Please try again."
            continue
        fi
        # Basic PAT validation (GitHub PATs are typically 40 chars for classic, 26+ for fine-grained)
        if [ ${#GIT_PAT} -ge 20 ]; then
            break
        else
            WARN "Personal Access Token seems too short. Please check and try again."
        fi
    done
    
    GIT_BRANCH=$(ask "Branch name" "main")
    
    # Validate SSH Username
    while true; do
        SSH_USER=$(ask "SSH Username" "")
        if [ -z "$SSH_USER" ]; then
            WARN "SSH Username is required. Please try again."
            continue
        fi
        # Basic username validation - allow more characters for SSH usernames
        if echo "$SSH_USER" | grep -qE '^[a-zA-Z0-9_.-]+$'; then
            break
        else
            WARN "Invalid username format: '$SSH_USER'. Use only letters, numbers, hyphens, underscores, and dots."
        fi
    done
    
    # Validate SSH Host
    while true; do
        SSH_HOST=$(ask "SSH Server IP/Hostname" "")
        if [ -z "$SSH_HOST" ]; then
            WARN "SSH Server IP/Hostname is required. Please try again."
            continue
        fi
        # Basic hostname/IP validation
        if echo "$SSH_HOST" | grep -qE '^[a-zA-Z0-9.-]+$'; then
            break
        else
            WARN "Invalid hostname/IP format. Please try again."
        fi
    done
    
    # Validate SSH Key
    while true; do
        SSH_KEY=$(ask "SSH Key Path" "$HOME/.ssh/id_rsa")
        if [ ! -f "$SSH_KEY" ]; then
            WARN "SSH key not found at: $SSH_KEY"
            SSH_KEY=$(ask "Please provide correct SSH Key Path" "")
            if [ -z "$SSH_KEY" ]; then
                ERR "SSH key is required"
                exit $E_INPUT
            fi
            continue
        fi
        # Check if key is readable
        if [ ! -r "$SSH_KEY" ]; then
            WARN "SSH key is not readable: $SSH_KEY"
            SSH_KEY=$(ask "Please provide readable SSH Key Path" "")
            continue
        fi
        break
    done
    
    # Validate Application Port
    while true; do
        APP_PORT=$(ask "Application Port" "3000")
        if ! validate_port "$APP_PORT"; then
            WARN "Invalid port number: $APP_PORT. Port must be between 1-65535."
            continue
        fi
        break
    done
    
    # Derive repository directory name
    REPO_DIR=$(derive_repo_dir "$GIT_REPO")
    
    INFO "Parameters collected successfully"
    INFO "Repository: $GIT_REPO"
    INFO "Branch: $GIT_BRANCH"
    INFO "SSH: $SSH_USER@$SSH_HOST"
    INFO "App Port: $APP_PORT"
}

# Clone or update repository
git_operations() {
    INFO "Setting up Git operations..."
    
    create_git_askpass
    
    if [ -d "$REPO_DIR" ]; then
        INFO "Repository exists, pulling latest changes..."
        cd "$REPO_DIR" || { ERR "Failed to enter repository directory"; exit $E_GIT; }
        
        # Explicitly set origin URL to refresh credentials
        RUN git remote set-url origin "$GIT_REPO"
        
        # Verify git operations with explicit exit status checks
        if ! RUN git fetch origin; then
            ERR "Git fetch failed"
            exit $E_GIT
        fi
        
        if ! RUN git checkout "$GIT_BRANCH"; then
            ERR "Git checkout failed for branch: $GIT_BRANCH"
            exit $E_GIT
        fi
        
        if ! RUN git pull origin "$GIT_BRANCH"; then
            ERR "Git pull failed"
            exit $E_GIT
        fi
    else
        INFO "Cloning repository..."
        if ! RUN git clone "$GIT_REPO"; then
            ERR "Git clone failed"
            exit $E_GIT
        fi
        
        cd "$REPO_DIR" || { ERR "Failed to enter repository directory"; exit $E_GIT; }
        
        if ! RUN git checkout "$GIT_BRANCH"; then
            ERR "Git checkout failed for branch: $GIT_BRANCH"
            exit $E_GIT
        fi
    fi
    
    # Verify Docker files exist
    if [ ! -f "Dockerfile" ] && [ ! -f "docker-compose.yml" ] && [ ! -f "docker-compose.yaml" ]; then
        ERR "No Dockerfile, docker-compose.yml, or docker-compose.yaml found in repository"
        exit $E_GIT
    fi
    
    INFO "Git operations completed successfully"
}

# Test SSH connectivity
test_ssh() {
    INFO "Testing SSH connectivity..."
    
    if ! RUN ssh -i "$SSH_KEY" -o ConnectTimeout=10 -o BatchMode=yes "$SSH_USER@$SSH_HOST" "echo 'SSH connection successful'"; then
        ERR "SSH connection failed"
        exit $E_SSH
    fi
    
    INFO "SSH connectivity verified"
}

# Detect distribution and package manager
detect_distro() {
    RUN ssh -i "$SSH_KEY" "$SSH_USER@$SSH_HOST" "
        if [ -f /etc/os-release ]; then
            . /etc/os-release
            echo \$ID
        elif [ -f /etc/redhat-release ]; then
            echo 'rhel'
        elif [ -f /etc/centos-release ]; then
            echo 'centos'
        else
            echo 'unknown'
        fi
    " > /tmp/distro_$$ 2>/dev/null || echo "unknown" > /tmp/distro_$$
    
    DISTRO=$(cat /tmp/distro_$$)
    rm -f /tmp/distro_$$
    echo "$DISTRO"
}

# Prepare remote environment
prepare_remote() {
    INFO "Preparing remote environment..."
    
    # Detect distribution
    DISTRO=$(detect_distro)
    INFO "Detected distribution: $DISTRO"
    
    case "$DISTRO" in
        ubuntu|debian)
            PKG_MGR="apt-get"
            PKG_INSTALL="sudo apt-get install -y"
            PKG_UPDATE="sudo apt-get update -y"
            ;;
        centos|rhel|fedora)
            PKG_MGR="yum"
            if [ "$DISTRO" = "fedora" ]; then
                PKG_MGR="dnf"
            fi
            PKG_INSTALL="sudo $PKG_MGR install -y"
            PKG_UPDATE="sudo $PKG_MGR update -y"
            ;;
        *)
            WARN "Unsupported distribution: $DISTRO. Attempting Ubuntu/Debian commands..."
            PKG_MGR="apt-get"
            PKG_INSTALL="sudo apt-get install -y"
            PKG_UPDATE="sudo apt-get update -y"
            ;;
    esac
    
    RUN ssh -i "$SSH_KEY" "$SSH_USER@$SSH_HOST" "
        set -e
        echo 'Updating system packages...'
        $PKG_UPDATE
        
        echo 'Installing Docker...'
        if ! command -v docker >/dev/null 2>&1; then
            curl -fsSL https://get.docker.com -o get-docker.sh
            sudo sh get-docker.sh
            sudo usermod -aG docker \$USER
        fi
        
        echo 'Installing Docker Compose...'
        if ! command -v docker-compose >/dev/null 2>&1; then
            sudo curl -L \"https://github.com/docker/compose/releases/latest/download/docker-compose-\$(uname -s)-\$(uname -m)\" -o /usr/local/bin/docker-compose
            sudo chmod +x /usr/local/bin/docker-compose
        fi
        
        echo 'Installing Nginx...'
        if ! command -v nginx >/dev/null 2>&1; then
            $PKG_INSTALL nginx
        fi
        
        echo 'Starting services...'
        sudo systemctl enable docker
        sudo systemctl start docker
        sudo systemctl enable nginx
        sudo systemctl start nginx
        
        echo 'Verifying service status...'
        if ! sudo systemctl is-active --quiet docker; then
            echo 'Docker service is not running'
            exit 1
        fi
        
        if ! sudo systemctl is-active --quiet nginx; then
            echo 'Nginx service is not running'
            exit 1
        fi
        
        echo 'Remote environment prepared successfully'
    " || { ERR "Failed to prepare remote environment"; exit $E_REMOTE; }
    
    INFO "Remote environment prepared successfully"
}

# Wait for container to be ready
wait_for_container() {
    local container_name=$1
    local max_attempts=30
    local attempt=1
    
    INFO "Waiting for container $container_name to be ready..."
    
    while [ $attempt -le $max_attempts ]; do
        if RUN ssh -i "$SSH_KEY" "$SSH_USER@$SSH_HOST" "
            if docker ps | grep -q $container_name; then
                # Check if container is healthy (not just running)
                if docker exec $container_name curl -f http://127.0.0.1:$APP_PORT >/dev/null 2>&1; then
                    echo 'ready'
                else
                    echo 'starting'
                fi
            else
                echo 'not_running'
            fi
        " | grep -q "ready"; then
            INFO "Container $container_name is ready"
            return 0
        fi
        
        INFO "Attempt $attempt/$max_attempts: Container not ready yet, waiting 2 seconds..."
        sleep 2
        attempt=$((attempt + 1))
    done
    
    ERR "Container $container_name failed to become ready after $max_attempts attempts"
    return 1
}

# Deploy application
deploy_app() {
    INFO "Deploying application..."
    
    # Create temporary SSH key file for rsync
    cp "$SSH_KEY" "/tmp/ssh_key_$$"
    chmod 600 "/tmp/ssh_key_$$"
    
    # Create production directory on remote server
    RUN ssh -i "$SSH_KEY" "$SSH_USER@$SSH_HOST" "
        sudo mkdir -p /opt/$REPO_DIR
        sudo chown \$USER:\$USER /opt/$REPO_DIR
    "
    
    # Sync files to remote server (production path)
    INFO "Syncing files to remote server..."
    RUN rsync -avz -e "ssh -i /tmp/ssh_key_$$" --exclude='.git' ./ "$SSH_USER@$SSH_HOST:/opt/$REPO_DIR/"
    
    # Deploy on remote server
    RUN ssh -i "$SSH_KEY" "$SSH_USER@$SSH_HOST" "
        set -e
        cd /opt/$REPO_DIR
        
        echo 'Stopping existing containers...'
        docker-compose down 2>/dev/null || true
        docker stop \$(docker ps -q --filter \"name=$REPO_DIR\") 2>/dev/null || true
        docker rm \$(docker ps -aq --filter \"name=$REPO_DIR\") 2>/dev/null || true
        
        echo 'Building and starting containers...'
        if [ -f 'docker-compose.yml' ] || [ -f 'docker-compose.yaml' ]; then
            docker-compose up -d --build
        else
            docker build -t $REPO_DIR .
            docker run -d --name $REPO_DIR -p 127.0.0.1:$APP_PORT:$APP_PORT $REPO_DIR
        fi
    " || { ERR "Application deployment failed"; exit $E_DEPLOY; }
    
    # Wait for container to be ready with health checks
    if ! wait_for_container "$REPO_DIR"; then
        ERR "Container health check failed"
        RUN ssh -i "$SSH_KEY" "$SSH_USER@$SSH_HOST" "docker logs $REPO_DIR" || true
        exit $E_DEPLOY
    fi
    
    INFO "Application deployed successfully"
}

# Configure Nginx
configure_nginx() {
    INFO "Configuring Nginx reverse proxy..."
    
    RUN ssh -i "$SSH_KEY" "$SSH_USER@$SSH_HOST" "
        set -e
        
        echo 'Creating Nginx configuration...'
        sudo tee /etc/nginx/sites-available/$REPO_DIR <<EOF
# HTTP server block
server {
    listen 80;
    server_name _;
    
    # Redirect HTTP to HTTPS (when SSL is configured)
    # return 301 https://\$server_name\$request_uri;
    
    # For now, serve HTTP directly
    location / {
        proxy_pass http://127.0.0.1:$APP_PORT;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_set_header X-Forwarded-Host \$host;
        proxy_set_header X-Forwarded-Port \$server_port;
        
        # Timeout settings
        proxy_connect_timeout 60s;
        proxy_send_timeout 60s;
        proxy_read_timeout 60s;
        
        # Buffer settings
        proxy_buffering on;
        proxy_buffer_size 4k;
        proxy_buffers 8 4k;
    }
    
    # Health check endpoint
    location /health {
        access_log off;
        return 200 'healthy\n';
        add_header Content-Type text/plain;
    }
}

# HTTPS server block (placeholder for SSL configuration)
# Uncomment and configure when SSL certificates are available
# server {
#     listen 443 ssl http2;
#     server_name _;
#     
#     # SSL configuration
#     ssl_certificate /etc/ssl/certs/your-cert.pem;
#     ssl_certificate_key /etc/ssl/private/your-key.pem;
#     ssl_protocols TLSv1.2 TLSv1.3;
#     ssl_ciphers ECDHE-RSA-AES256-GCM-SHA512:DHE-RSA-AES256-GCM-SHA512:ECDHE-RSA-AES256-GCM-SHA384:DHE-RSA-AES256-GCM-SHA384;
#     ssl_prefer_server_ciphers off;
#     
#     location / {
#         proxy_pass http://127.0.0.1:$APP_PORT;
#         proxy_set_header Host \$host;
#         proxy_set_header X-Real-IP \$remote_addr;
#         proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
#         proxy_set_header X-Forwarded-Proto https;
#         proxy_set_header X-Forwarded-Host \$host;
#         proxy_set_header X-Forwarded-Port 443;
#         
#         # Timeout settings
#         proxy_connect_timeout 60s;
#         proxy_send_timeout 60s;
#         proxy_read_timeout 60s;
#         
#         # Buffer settings
#         proxy_buffering on;
#         proxy_buffer_size 4k;
#         proxy_buffers 8 4k;
#     }
# }
EOF
        
        echo 'Enabling site...'
        sudo ln -sf /etc/nginx/sites-available/$REPO_DIR /etc/nginx/sites-enabled/
        
        echo 'Removing default site...'
        sudo rm -f /etc/nginx/sites-enabled/default
        
        echo 'Testing Nginx configuration...'
        if ! sudo nginx -t; then
            echo 'Nginx configuration test failed'
            exit 1
        fi
        
        echo 'Reloading Nginx...'
        if ! sudo systemctl reload nginx; then
            echo 'Failed to reload Nginx'
            exit 1
        fi
        
        echo 'Verifying Nginx is running...'
        if ! sudo systemctl is-active --quiet nginx; then
            echo 'Nginx is not running after reload'
            exit 1
        fi
        
        echo 'Nginx configured successfully'
    " || { ERR "Nginx configuration failed"; exit $E_NGINX; }
    
    INFO "Nginx configured successfully"
    INFO "SSL configuration placeholder added - configure certificates for HTTPS"
}

# Validate deployment
validate_deployment() {
    INFO "Validating deployment..."
    
    # Test local connectivity
    RUN ssh -i "$SSH_KEY" "$SSH_USER@$SSH_HOST" "
        echo 'Testing local connectivity...'
        curl -f http://127.0.0.1:$APP_PORT >/dev/null 2>&1 || {
            echo 'Local connectivity test failed'
            exit 1
        }
        echo 'Local connectivity test passed'
    " || { ERR "Local connectivity test failed"; exit $E_DEPLOY; }
    
    # Test external connectivity from remote server
    RUN ssh -i "$SSH_KEY" "$SSH_USER@$SSH_HOST" "
        echo 'Testing external connectivity from remote server...'
        curl -f http://localhost >/dev/null 2>&1 || {
            echo 'External connectivity test failed'
            exit 1
        }
        echo 'External connectivity test passed'
    " || { ERR "External connectivity test failed"; exit $E_DEPLOY; }
    
    # Test external reachability from local machine
    INFO "Testing external reachability from local machine..."
    if command -v curl >/dev/null 2>&1; then
        if curl -f --connect-timeout 10 --max-time 30 "http://$SSH_HOST" >/dev/null 2>&1; then
            INFO "External reachability test passed"
        else
            WARN "External reachability test failed - application may not be accessible from external networks"
            WARN "Check firewall settings and ensure port 80 is open"
        fi
    else
        WARN "curl not available locally - skipping external reachability test"
    fi
    
    # Test health endpoint
    INFO "Testing health endpoint..."
    if command -v curl >/dev/null 2>&1; then
        if curl -f --connect-timeout 10 --max-time 30 "http://$SSH_HOST/health" >/dev/null 2>&1; then
            INFO "Health endpoint test passed"
        else
            WARN "Health endpoint test failed - health check may not be working"
        fi
    fi
    
    INFO "Deployment validation completed"
    INFO "Application is accessible at: http://$SSH_HOST"
    INFO "Health check available at: http://$SSH_HOST/health"
}

# Cleanup function
cleanup_deployment() {
    INFO "Cleaning up deployment..."
    
    RUN ssh -i "$SSH_KEY" "$SSH_USER@$SSH_HOST" "
        set -e
        
        echo 'Stopping containers...'
        cd /opt/$REPO_DIR 2>/dev/null || true
        docker-compose down 2>/dev/null || true
        docker stop \$(docker ps -q --filter \"name=$REPO_DIR\") 2>/dev/null || true
        docker rm \$(docker ps -aq --filter \"name=$REPO_DIR\") 2>/dev/null || true
        
        echo 'Removing Docker images...'
        docker rmi \$(docker images -q --filter \"reference=$REPO_DIR\") 2>/dev/null || true
        
        echo 'Removing Nginx configuration...'
        sudo rm -f /etc/nginx/sites-enabled/$REPO_DIR
        sudo rm -f /etc/nginx/sites-available/$REPO_DIR
        sudo systemctl reload nginx 2>/dev/null || true
        
        echo 'Removing application files...'
        sudo rm -rf /opt/$REPO_DIR
        
        echo 'Cleaning up Docker system...'
        docker system prune -f 2>/dev/null || true
        
        echo 'Cleanup completed'
    " || { ERR "Cleanup failed"; exit $E_DEPLOY; }
    
    INFO "Cleanup completed successfully"
}

# Main execution
main() {
    INFO "Starting deployment process..."
    INFO "Script version: 1.1.0 (Enhanced with bug fixes)"
    INFO "Log file: $LOG_FILE"
    
    # Check required commands
    INFO "Checking required commands..."
    need_cmd git
    need_cmd ssh
    need_cmd rsync
    need_cmd curl
    INFO "All required commands found"
    
    if [ "$CLEANUP_ONLY" = "1" ]; then
        INFO "Cleanup mode enabled"
        collect_inputs
        cleanup_deployment
        cleanup
        INFO "Cleanup completed"
exit 0
    fi
    
    # Main deployment flow
    INFO "Starting main deployment flow..."
    collect_inputs
    git_operations
    test_ssh
    prepare_remote
    deploy_app
    configure_nginx
    validate_deployment
    
    cleanup
    INFO "Deployment completed successfully!"
    INFO "Application is accessible at: http://$SSH_HOST"
    INFO "Check the log file for detailed information: $LOG_FILE"
}

# Set up cleanup trap
trap cleanup EXIT

# Run main function
main "$@"