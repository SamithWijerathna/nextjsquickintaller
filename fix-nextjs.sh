#!/bin/bash
#
# HestiaCP Next.js - Diagnostic and Fix Script
# This will diagnose issues and provide a working solution
#

echo "================================================"
echo "HestiaCP Next.js Diagnostic Tool"
echo "================================================"
echo ""

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Check if root
if [ "$EUID" -ne 0 ]; then 
    echo -e "${RED}❌ Must run as root${NC}"
    exit 1
fi

echo -e "${YELLOW}📊 Running diagnostics...${NC}"
echo ""

# Check HestiaCP installation
echo -n "Checking HestiaCP... "
if [ -d "/usr/local/hestia" ]; then
    echo -e "${GREEN}✓${NC}"
    HESTIA_VERSION=$(cat /usr/local/hestia/version 2>/dev/null || echo "unknown")
    echo "   Version: $HESTIA_VERSION"
else
    echo -e "${RED}✗ Not found${NC}"
    exit 1
fi

# Check HestiaCP web app directory structure
echo -n "Checking web app structure... "
if [ -d "/usr/local/hestia/web/src/app/WebApp/Installers" ]; then
    echo -e "${GREEN}✓${NC}"
else
    echo -e "${RED}✗ Not found${NC}"
    echo "   Creating directory..."
    mkdir -p /usr/local/hestia/web/src/app/WebApp/Installers
fi

# Check logs
echo ""
echo -e "${YELLOW}📋 Recent errors from logs:${NC}"
echo "----------------------------------------"
tail -20 /var/log/hestia/error.log 2>/dev/null | tail -10
echo "----------------------------------------"
echo ""

# Check PHP
echo -n "Checking PHP... "
if command -v php &> /dev/null; then
    PHP_VERSION=$(php -v | head -n 1 | cut -d ' ' -f 2)
    echo -e "${GREEN}✓${NC} Version: $PHP_VERSION"
else
    echo -e "${RED}✗ Not found${NC}"
fi

# Check if web apps list exists
echo -n "Checking apps list... "
if [ -f "/usr/local/hestia/web/list/apps.php" ]; then
    echo -e "${GREEN}✓${NC}"
else
    echo -e "${RED}✗ Not found${NC}"
fi

echo ""
echo "================================================"
echo -e "${YELLOW}🔧 Applying fix...${NC}"
echo "================================================"
echo ""

# Instead of trying to integrate with HestiaCP's installer system,
# we'll create a SIMPLE CLI tool that works for sure

echo "Creating standalone deployment tool..."

cat > /usr/local/bin/hestia-nextjs << 'DEPLOYEOF'
#!/bin/bash
#
# HestiaCP Next.js Deployment Tool
# Simple CLI tool that works without web interface
#

set -e

show_help() {
    cat << EOF
HestiaCP Next.js Deployment Tool

Usage:
    hestia-nextjs deploy <domain> <git-repo> [app-name] [port]
    hestia-nextjs list
    hestia-nextjs remove <domain>
    hestia-nextjs update <domain>
    hestia-nextjs status <domain>

Examples:
    hestia-nextjs deploy mysite.com https://github.com/user/repo.git
    hestia-nextjs deploy mysite.com https://github.com/user/repo.git myapp 3001
    hestia-nextjs list
    hestia-nextjs update mysite.com
    hestia-nextjs status mysite.com

EOF
}

get_user_from_domain() {
    local domain=$1
    grep "DOMAIN='$domain'" /usr/local/hestia/data/users/*/web.conf 2>/dev/null | cut -d'/' -f7 | head -1
}

deploy_app() {
    local DOMAIN=$1
    local GIT_REPO=$2
    local APP_NAME=${3:-"nextjs-app"}
    local PORT=${4:-3000}
    
    if [ -z "$DOMAIN" ] || [ -z "$GIT_REPO" ]; then
        echo "Error: Domain and Git repository required"
        show_help
        exit 1
    fi
    
    echo "================================================"
    echo "Deploying Next.js Application"
    echo "================================================"
    echo "Domain: $DOMAIN"
    echo "Git: $GIT_REPO"
    echo "App: $APP_NAME"
    echo "Port: $PORT"
    echo "================================================"
    
    # Get user
    USER=$(get_user_from_domain "$DOMAIN")
    if [ -z "$USER" ]; then
        echo "❌ Error: Domain $DOMAIN not found"
        echo "Create the domain in HestiaCP first!"
        exit 1
    fi
    
    echo "✅ User: $USER"
    
    # Install dependencies
    if ! command -v node &> /dev/null; then
        echo "📦 Installing Node.js..."
        curl -fsSL https://deb.nodesource.com/setup_20.x | bash -
        apt-get install -y nodejs
    fi
    
    if ! command -v pm2 &> /dev/null; then
        echo "📦 Installing PM2..."
        npm install -g pm2
    fi
    
    # Paths
    APP_DIR="/home/$USER/web/$DOMAIN/nextjs"
    PUBLIC_DIR="/home/$USER/web/$DOMAIN/public_html"
    CONF_DIR="/home/$USER/conf/web/$DOMAIN"
    
    # Check port availability
    if netstat -tuln | grep -q ":$PORT "; then
        echo "⚠️  Port $PORT is in use, finding another..."
        while netstat -tuln | grep -q ":$PORT "; do
            PORT=$((PORT + 1))
        done
        echo "✅ Using port: $PORT"
    fi
    
    # Create directories
    mkdir -p "$APP_DIR/logs"
    mkdir -p "$CONF_DIR"
    
    # Clone or update
    if [ -d "$APP_DIR/.git" ]; then
        echo "📥 Updating repository..."
        cd "$APP_DIR"
        sudo -u $USER git pull
    else
        echo "📥 Cloning repository..."
        sudo -u $USER git clone "$GIT_REPO" "$APP_DIR"
        cd "$APP_DIR"
    fi
    
    # Install and build
    echo "📦 Installing dependencies..."
    sudo -u $USER npm install
    
    echo "🔨 Building application..."
    sudo -u $USER npm run build 2>&1 | tee logs/build.log
    
    # Create PM2 config
    cat > ecosystem.config.js << PMEOF
module.exports = {
  apps: [{
    name: '$APP_NAME',
    script: 'node_modules/.bin/next',
    args: 'start',
    cwd: '$APP_DIR',
    instances: 1,
    autorestart: true,
    env: {
      NODE_ENV: 'production',
      PORT: $PORT
    },
    error_file: 'logs/error.log',
    out_file: 'logs/out.log'
  }]
};
PMEOF
    
    # Create scripts
    cat > start.sh << 'STARTEOF'
#!/bin/bash
cd "$(dirname "$0")"
pm2 start ecosystem.config.js
pm2 save
STARTEOF
    
    cat > stop.sh << 'STOPEOF'
#!/bin/bash
cd "$(dirname "$0")"
pm2 stop ecosystem.config.js
STOPEOF
    
    cat > restart.sh << 'RESTARTEOF'
#!/bin/bash
cd "$(dirname "$0")"
pm2 restart ecosystem.config.js
RESTARTEOF
    
    cat > update.sh << 'UPDATEEOF'
#!/bin/bash
cd "$(dirname "$0")"
echo "Updating..."
git pull
npm install
npm run build
pm2 restart ecosystem.config.js
echo "✅ Updated!"
UPDATEEOF
    
    chmod +x *.sh
    chown -R $USER:$USER "$APP_DIR"
    
    # Configure Nginx
    cat > "$CONF_DIR/nginx.conf_nextjs" << NGEOF
location / {
    proxy_pass http://127.0.0.1:$PORT;
    proxy_http_version 1.1;
    proxy_set_header Upgrade \$http_upgrade;
    proxy_set_header Connection 'upgrade';
    proxy_set_header Host \$host;
    proxy_set_header X-Real-IP \$remote_addr;
    proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto \$scheme;
    proxy_cache_bypass \$http_upgrade;
}

location /_next/ {
    proxy_pass http://127.0.0.1:$PORT;
}

location /api/ {
    proxy_pass http://127.0.0.1:$PORT;
    proxy_http_version 1.1;
    proxy_set_header Upgrade \$http_upgrade;
    proxy_set_header Connection 'upgrade';
}
NGEOF
    
    # Create manager interface
    cat > "$PUBLIC_DIR/nextjs-manager.php" << 'MANAGEREOF'
<?php
$APP_DIR = dirname(__DIR__) . '/nextjs';
session_start();
$PASSWORD = 'admin123';

if (!isset($_SESSION['auth'])) {
    if (!isset($_POST['pass']) || $_POST['pass'] !== $PASSWORD) {
        echo '<!DOCTYPE html><html><head><title>Login</title><style>body{font-family:sans-serif;display:flex;align-items:center;justify-content:center;height:100vh;background:linear-gradient(135deg,#667eea,#764ba2);margin:0}.box{background:#fff;padding:40px;border-radius:10px;max-width:400px;width:100%}input,button{width:100%;padding:12px;margin:8px 0;border-radius:5px;box-sizing:border-box}button{background:#667eea;color:#fff;border:none;cursor:pointer;font-weight:600}</style></head><body><div class="box"><h2>🚀 Next.js Manager</h2><form method="POST"><input type="password" name="pass" placeholder="Password" required><button>Login</button></form></div></body></html>';
        exit;
    }
    $_SESSION['auth'] = true;
}

if (isset($_GET['action'])) {
    $cmds = ['start'=>'./start.sh','stop'=>'./stop.sh','restart'=>'./restart.sh','update'=>'./update.sh','status'=>'pm2 jlist','logs'=>'tail -100 logs/out.log','errors'=>'tail -100 logs/error.log','git'=>'git status'];
    $output = isset($cmds[$_GET['action']]) ? shell_exec("cd $APP_DIR && {$cmds[$_GET['action']]} 2>&1") : 'Invalid';
    if ($_GET['action'] === 'logout') { session_destroy(); header('Location: ?'); exit; }
    header('Content-Type: application/json');
    echo json_encode(['output' => $output]);
    exit;
}
?>
<!DOCTYPE html>
<html><head><title>Next.js Manager</title><meta name="viewport" content="width=device-width,initial-scale=1">
<style>*{margin:0;padding:0;box-sizing:border-box}body{font-family:sans-serif;background:#f5f5f5;padding:20px}.container{max-width:1200px;margin:0 auto;background:#fff;border-radius:10px;overflow:hidden}.header{background:linear-gradient(135deg,#667eea,#764ba2);color:#fff;padding:30px}.controls{display:grid;grid-template-columns:repeat(auto-fit,minmax(120px,1fr));gap:10px;padding:20px;background:#f7fafc}button{padding:12px;border:none;border-radius:6px;cursor:pointer;font-weight:600;color:#fff}.btn-success{background:#48bb78}.btn-danger{background:#f56565}.btn-warning{background:#ed8936}.btn-info{background:#4299e1}.section{padding:25px;border-bottom:1px solid #e2e8f0}.section h2{margin-bottom:15px}.output{background:#1a202c;color:#e2e8f0;padding:20px;border-radius:6px;font-family:monospace;font-size:13px;max-height:400px;overflow-y:auto;white-space:pre-wrap}</style>
</head><body>
<div class="container">
<div class="header"><h1>🚀 Next.js Manager</h1></div>
<div class="controls">
<button class="btn-success" onclick="run('start')">▶️ Start</button>
<button class="btn-danger" onclick="run('stop')">⏹️ Stop</button>
<button class="btn-warning" onclick="run('restart')">🔄 Restart</button>
<button class="btn-info" onclick="run('update')">⬆️ Update</button>
<button class="btn-info" onclick="run('status')">📊 Status</button>
<button class="btn-danger" onclick="run('logout')">🚪 Logout</button>
</div>
<div class="section"><h2>Status</h2><div class="output" id="status">Loading...</div></div>
<div class="section"><h2>Git</h2><div class="output" id="git">Loading...</div></div>
<div class="section"><h2>Logs</h2><div class="output" id="logs">Loading...</div></div>
<div class="section"><h2>Errors</h2><div class="output" id="errors">Loading...</div></div>
<div class="section"><h2>Output</h2><div class="output" id="out">Ready</div></div>
</div>
<script>
function run(a){document.getElementById('out').textContent='Running '+a+'...';fetch('?action='+a).then(r=>r.json()).then(d=>{document.getElementById('out').textContent=d.output;if(a==='status')document.getElementById('status').textContent=d.output;setTimeout(load,1000)});}
function load(){fetch('?action=status').then(r=>r.json()).then(d=>document.getElementById('status').textContent=d.output);fetch('?action=git').then(r=>r.json()).then(d=>document.getElementById('git').textContent=d.output);fetch('?action=logs').then(r=>r.json()).then(d=>document.getElementById('logs').textContent=d.output);fetch('?action=errors').then(r=>r.json()).then(d=>document.getElementById('errors').textContent=d.output);}
setInterval(load,5000);load();
</script>
</body></html>
MANAGEREOF
    
    chown $USER:$USER "$PUBLIC_DIR/nextjs-manager.php"
    
    # Start app
    echo "🚀 Starting application..."
    cd "$APP_DIR"
    sudo -u $USER pm2 delete $APP_NAME 2>/dev/null || true
    sudo -u $USER pm2 start ecosystem.config.js
    sudo -u $USER pm2 save
    
    # Setup startup
    sudo -u $USER pm2 startup systemd -u $USER --hp /home/$USER 2>/dev/null || true
    
    # Restart Nginx
    systemctl reload nginx
    
    # Save deployment info
    cat > "$APP_DIR/.deployment-info" << INFOEOF
DOMAIN=$DOMAIN
APP_NAME=$APP_NAME
PORT=$PORT
GIT_REPO=$GIT_REPO
USER=$USER
DEPLOYED=$(date)
INFOEOF
    
    echo ""
    echo "================================================"
    echo "✅ Deployment Complete!"
    echo "================================================"
    echo ""
    echo "🌐 URLs:"
    echo "   App: https://$DOMAIN"
    echo "   Manager: https://$DOMAIN/nextjs-manager.php"
    echo "   Password: admin123"
    echo ""
    echo "📂 Location: $APP_DIR"
    echo "⚙️  Port: $PORT"
    echo ""
    echo "🔧 Commands:"
    echo "   Update: hestia-nextjs update $DOMAIN"
    echo "   Status: hestia-nextjs status $DOMAIN"
    echo "   Remove: hestia-nextjs remove $DOMAIN"
    echo ""
}

list_apps() {
    echo "================================================"
    echo "Deployed Next.js Applications"
    echo "================================================"
    echo ""
    
    found=0
    for info in /home/*/web/*/nextjs/.deployment-info; do
        if [ -f "$info" ]; then
            source "$info"
            echo "Domain: $DOMAIN"
            echo "  App Name: $APP_NAME"
            echo "  Port: $PORT"
            echo "  Deployed: $DEPLOYED"
            echo "  Status: $(sudo -u $USER pm2 show $APP_NAME 2>/dev/null | grep status | awk '{print $4}')"
            echo ""
            found=1
        fi
    done
    
    if [ $found -eq 0 ]; then
        echo "No deployed applications found"
    fi
}

update_app() {
    local DOMAIN=$1
    USER=$(get_user_from_domain "$DOMAIN")
    APP_DIR="/home/$USER/web/$DOMAIN/nextjs"
    
    if [ ! -d "$APP_DIR" ]; then
        echo "❌ No Next.js app found for $DOMAIN"
        exit 1
    fi
    
    echo "🔄 Updating $DOMAIN..."
    cd "$APP_DIR"
    sudo -u $USER bash update.sh
}

status_app() {
    local DOMAIN=$1
    USER=$(get_user_from_domain "$DOMAIN")
    APP_DIR="/home/$USER/web/$DOMAIN/nextjs"
    
    if [ -f "$APP_DIR/.deployment-info" ]; then
        source "$APP_DIR/.deployment-info"
        echo "Domain: $DOMAIN"
        echo "App: $APP_NAME"
        echo "Port: $PORT"
        echo ""
        sudo -u $USER pm2 show $APP_NAME
    else
        echo "❌ No app found"
    fi
}

remove_app() {
    local DOMAIN=$1
    USER=$(get_user_from_domain "$DOMAIN")
    APP_DIR="/home/$USER/web/$DOMAIN/nextjs"
    
    if [ ! -d "$APP_DIR" ]; then
        echo "❌ No app found"
        exit 1
    fi
    
    source "$APP_DIR/.deployment-info"
    
    echo "🗑️  Removing $DOMAIN..."
    sudo -u $USER pm2 delete $APP_NAME 2>/dev/null || true
    sudo -u $USER pm2 save
    rm -rf "$APP_DIR"
    rm -f "/home/$USER/conf/web/$DOMAIN/nginx.conf_nextjs"
    systemctl reload nginx
    echo "✅ Removed"
}

# Main
case "${1:-}" in
    deploy)
        shift
        deploy_app "$@"
        ;;
    list)
        list_apps
        ;;
    update)
        update_app "$2"
        ;;
    status)
        status_app "$2"
        ;;
    remove)
        remove_app "$2"
        ;;
    *)
        show_help
        ;;
esac
DEPLOYEOF

chmod +x /usr/local/bin/hestia-nextjs

echo -e "${GREEN}✅ Tool installed: /usr/local/bin/hestia-nextjs${NC}"
echo ""
echo "================================================"
echo -e "${GREEN}✅ Fix Applied Successfully!${NC}"
echo "================================================"
echo ""
echo "Now you can deploy Next.js apps using:"
echo ""
echo -e "${YELLOW}  hestia-nextjs deploy rchem.lk https://github.com/user/repo.git${NC}"
echo ""
echo "Other commands:"
echo "  hestia-nextjs list              - List all apps"
echo "  hestia-nextjs status rchem.lk   - Check status"
echo "  hestia-nextjs update rchem.lk   - Update app"
echo "  hestia-nextjs remove rchem.lk   - Remove app"
echo ""
echo "================================================"
