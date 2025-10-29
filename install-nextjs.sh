#!/bin/bash
#
# HestiaCP Next.js Quick Installer - Fixed Version
# This creates a working quick install option in HestiaCP
#

set -e

echo "================================================"
echo "HestiaCP Next.js Quick Install - Setup"
echo "================================================"
echo ""

# Check root
if [ "$EUID" -ne 0 ]; then 
    echo "❌ Must run as root: sudo bash $0"
    exit 1
fi

# Check HestiaCP
if [ ! -d "/usr/local/hestia" ]; then
    echo "❌ HestiaCP not found"
    exit 1
fi

echo "✅ HestiaCP detected"

# Install dependencies
echo "📦 Installing dependencies..."
if ! command -v node &> /dev/null; then
    curl -fsSL https://deb.nodesource.com/setup_20.x | bash -
    apt-get install -y nodejs
fi

if ! command -v pm2 &> /dev/null; then
    npm install -g pm2
fi

echo "✅ Dependencies installed"

# Create directories
mkdir -p /usr/local/hestia/web/src/app/WebApp/Installers/NextJS

# Create the installer class (Fixed version)
cat > /usr/local/hestia/web/src/app/WebApp/Installers/NextJS/NextJSSetup.php << 'PHPEOF'
<?php

namespace Hestia\WebApp\Installers\NextJS;

use Hestia\WebApp\Installers\BaseSetup as BaseSetup;

class NextJSSetup extends BaseSetup {
    
    protected $appInfo = [
        'name' => 'NextJS',
        'group' => 'framework',
        'enabled' => true,
        'version' => 'latest',
        'thumbnail' => 'nextjs.png'
    ];

    protected $appname = 'nextjs';
    
    protected $config = [
        'form' => [
            'git_repo' => [
                'type' => 'text',
                'placeholder' => 'https://github.com/username/repo.git'
            ],
            'app_name' => [
                'type' => 'text',
                'value' => 'nextjs-app'
            ],
            'node_version' => [
                'type' => 'select',
                'options' => ['18' => 'Node 18', '20' => 'Node 20', '21' => 'Node 21'],
                'value' => '20'
            ]
        ]
    ];

    public function install(array $options = []): bool {
        try {
            parent::install($options);
            parent::setup($options);

            $git_repo = trim($options['git_repo'] ?? '');
            $app_name = trim($options['app_name'] ?? 'nextjs-app');
            $node_version = $options['node_version'] ?? '20';

            if (empty($git_repo)) {
                throw new \Exception('Git repository URL is required');
            }

            $user = $this->appcontext->user();
            $domain = $this->appcontext->domain();
            
            $app_dir = "/home/$user/web/$domain/nextjs";
            $public_dir = "/home/$user/web/$domain/public_html";
            
            // Create directories
            if (!is_dir($app_dir)) {
                mkdir($app_dir, 0755, true);
            }
            if (!is_dir("$app_dir/logs")) {
                mkdir("$app_dir/logs", 0755, true);
            }
            
            // Find port
            $port = 3000;
            while (true) {
                $check = shell_exec("netstat -tuln | grep ':$port ' 2>/dev/null");
                if (empty($check)) break;
                $port++;
                if ($port > 3999) $port = 3000;
            }
            
            // Clone repo
            exec("cd $app_dir && sudo -u $user git clone '$git_repo' . 2>&1", $output, $ret);
            if ($ret !== 0) {
                throw new \Exception("Git clone failed: " . implode("\n", $output));
            }
            
            // Install dependencies
            exec("cd $app_dir && sudo -u $user npm install 2>&1", $output, $ret);
            
            // Build
            exec("cd $app_dir && sudo -u $user npm run build 2>&1 > logs/build.log", $output, $ret);
            
            // Create PM2 config
            $pm2_config = "module.exports = {
  apps: [{
    name: '$app_name',
    script: 'node_modules/.bin/next',
    args: 'start',
    cwd: '$app_dir',
    instances: 1,
    autorestart: true,
    env: {
      NODE_ENV: 'production',
      PORT: $port
    },
    error_file: '$app_dir/logs/error.log',
    out_file: '$app_dir/logs/out.log'
  }]
};";
            
            file_put_contents("$app_dir/ecosystem.config.js", $pm2_config);
            
            // Create scripts
            $scripts = [
                'start.sh' => "#!/bin/bash\ncd $app_dir\npm2 start ecosystem.config.js\npm2 save",
                'stop.sh' => "#!/bin/bash\ncd $app_dir\npm2 stop ecosystem.config.js",
                'restart.sh' => "#!/bin/bash\ncd $app_dir\npm2 restart ecosystem.config.js",
                'update.sh' => "#!/bin/bash\ncd $app_dir\ngit pull\nnpm install\nnpm run build\npm2 restart ecosystem.config.js",
                'build.sh' => "#!/bin/bash\ncd $app_dir\nnpm run build 2>&1 | tee logs/build.log"
            ];
            
            foreach ($scripts as $name => $content) {
                file_put_contents("$app_dir/$name", $content);
                chmod("$app_dir/$name", 0755);
            }
            
            // Fix ownership
            exec("chown -R $user:$user $app_dir");
            
            // Start app
            exec("cd $app_dir && sudo -u $user pm2 start ecosystem.config.js 2>&1");
            exec("sudo -u $user pm2 save 2>&1");
            
            // Configure Nginx
            $nginx_config = "location / {
    proxy_pass http://127.0.0.1:$port;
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
    proxy_pass http://127.0.0.1:$port;
}

location /api/ {
    proxy_pass http://127.0.0.1:$port;
    proxy_http_version 1.1;
    proxy_set_header Upgrade \$http_upgrade;
    proxy_set_header Connection 'upgrade';
}";

            $nginx_conf_dir = "/home/$user/conf/web/$domain";
            if (!is_dir($nginx_conf_dir)) {
                mkdir($nginx_conf_dir, 0755, true);
            }
            
            file_put_contents("$nginx_conf_dir/nginx.conf_nextjs", $nginx_config);
            
            // Create web interface
            $this->createInterface($public_dir, $app_dir, $user);
            
            // Restart web server
            exec("/usr/local/hestia/bin/v-restart-web");
            
            // Save config
            $this->appcontext->setConfiguration([
                'app_name' => $app_name,
                'git_repo' => $git_repo,
                'port' => $port,
                'app_dir' => $app_dir
            ]);

            return true;
            
        } catch (\Exception $e) {
            error_log("NextJS Install Error: " . $e->getMessage());
            throw $e;
        }
    }
    
    private function createInterface($public_dir, $app_dir, $user) {
        $interface = '<?php
$APP_DIR = "' . $app_dir . '";
session_start();
$PASSWORD = "hestia123";

if (!isset($_SESSION["auth"])) {
    if (!isset($_POST["pass"]) || $_POST["pass"] !== $PASSWORD) {
        echo "<!DOCTYPE html><html><head><title>Login</title><style>body{font-family:sans-serif;display:flex;align-items:center;justify-content:center;height:100vh;background:linear-gradient(135deg,#667eea,#764ba2);margin:0}.box{background:#fff;padding:40px;border-radius:10px;max-width:400px;width:100%}input,button{width:100%;padding:12px;margin:8px 0;border-radius:5px;box-sizing:border-box}button{background:#667eea;color:#fff;border:none;cursor:pointer;font-weight:600}</style></head><body><div class=\"box\"><h2>App Manager</h2><form method=\"POST\"><input type=\"password\" name=\"pass\" placeholder=\"Password\" required><button>Login</button></form></div></body></html>";
        exit;
    }
    $_SESSION["auth"] = true;
}

if (isset($_GET["action"])) {
    $action = $_GET["action"];
    if ($action === "logout") {
        session_destroy();
        header("Location: ?");
        exit;
    }
    
    $cmds = [
        "start" => "./start.sh",
        "stop" => "./stop.sh",
        "restart" => "./restart.sh",
        "update" => "./update.sh",
        "build" => "./build.sh",
        "status" => "pm2 jlist",
        "logs" => "tail -100 logs/out.log",
        "errors" => "tail -100 logs/error.log",
        "git" => "git status"
    ];
    
    $output = "Invalid action";
    if (isset($cmds[$action])) {
        $output = shell_exec("cd $APP_DIR && " . $cmds[$action] . " 2>&1");
    }
    
    header("Content-Type: application/json");
    echo json_encode(["output" => $output]);
    exit;
}
?>
<!DOCTYPE html>
<html><head><title>Next.js Manager</title><meta name="viewport" content="width=device-width,initial-scale=1">
<style>*{margin:0;padding:0;box-sizing:border-box}body{font-family:sans-serif;background:#f5f5f5;padding:20px}.container{max-width:1200px;margin:0 auto;background:#fff;border-radius:10px;overflow:hidden}.header{background:linear-gradient(135deg,#667eea,#764ba2);color:#fff;padding:30px}.controls{display:grid;grid-template-columns:repeat(auto-fit,minmax(120px,1fr));gap:10px;padding:20px;background:#f7fafc}button{padding:12px;border:none;border-radius:6px;cursor:pointer;font-weight:600;color:#fff}.btn-success{background:#48bb78}.btn-danger{background:#f56565}.btn-warning{background:#ed8936}.btn-info{background:#4299e1}.btn-primary{background:#667eea}.section{padding:25px;border-bottom:1px solid #e2e8f0}.section h2{margin-bottom:15px;color:#2d3748}.output{background:#1a202c;color:#e2e8f0;padding:20px;border-radius:6px;font-family:monospace;font-size:13px;max-height:400px;overflow-y:auto;white-space:pre-wrap}</style>
</head><body>
<div class="container">
<div class="header"><h1>🚀 Next.js Manager</h1></div>
<div class="controls">
<button class="btn-success" onclick="run(\'start\')">▶ Start</button>
<button class="btn-danger" onclick="run(\'stop\')">⏹ Stop</button>
<button class="btn-warning" onclick="run(\'restart\')">🔄 Restart</button>
<button class="btn-info" onclick="run(\'build\')">🔨 Build</button>
<button class="btn-primary" onclick="run(\'update\')">⬆ Update</button>
<button class="btn-info" onclick="run(\'status\')">📊 Status</button>
<button class="btn-danger" onclick="run(\'logout\')">🚪 Logout</button>
</div>
<div class="section"><h2>Status</h2><div class="output" id="status">Loading...</div></div>
<div class="section"><h2>Git Status</h2><div class="output" id="git">Loading...</div></div>
<div class="section"><h2>Logs</h2><div class="output" id="logs">Loading...</div></div>
<div class="section"><h2>Errors</h2><div class="output" id="errors">Loading...</div></div>
<div class="section"><h2>Output</h2><div class="output" id="out">Ready</div></div>
</div>
<script>
function run(a){
    document.getElementById("out").textContent="Running "+a+"...";
    fetch("?action="+a).then(r=>r.json()).then(d=>{
        document.getElementById("out").textContent=d.output;
        if(a==="status")document.getElementById("status").textContent=d.output;
        setTimeout(load,1000);
    });
}
function load(){
    fetch("?action=status").then(r=>r.json()).then(d=>document.getElementById("status").textContent=d.output);
    fetch("?action=git").then(r=>r.json()).then(d=>document.getElementById("git").textContent=d.output);
    fetch("?action=logs").then(r=>r.json()).then(d=>document.getElementById("logs").textContent=d.output);
    fetch("?action=errors").then(r=>r.json()).then(d=>document.getElementById("errors").textContent=d.output);
}
setInterval(load,5000);
load();
</script>
</body></html>';
        
        file_put_contents("$public_dir/app-manager.php", $interface);
        chown("$public_dir/app-manager.php", $user);
    }
}
PHPEOF

echo "✅ Installer created"

# Set permissions
chmod 644 /usr/local/hestia/web/src/app/WebApp/Installers/NextJS/NextJSSetup.php

# Check if we need to register the app
if ! grep -q "NextJS" /usr/local/hestia/web/list/apps.php 2>/dev/null; then
    echo "📝 Registering app..."
    
    # Backup original file
    cp /usr/local/hestia/web/list/apps.php /usr/local/hestia/web/list/apps.php.bak 2>/dev/null || true
    
    # Add to apps list
    cat >> /usr/local/hestia/web/list/apps.php << 'APPSEOF'

// Next.js Quick Install
$apps[] = [
    'name' => 'NextJS',
    'installer' => 'NextJS\\NextJSSetup',
    'category' => 'framework',
    'enabled' => true
];
APPSEOF
fi

echo "🔄 Restarting HestiaCP..."
systemctl restart hestia 2>/dev/null || service hestia restart

sleep 2

echo ""
echo "================================================"
echo "✅ Installation Complete!"
echo "================================================"
echo ""
echo "📝 How to use:"
echo ""
echo "1. Login to HestiaCP"
echo "2. Go to: WEB → Select Domain → Edit"
echo "3. Find 'Quick Install' section"
echo "4. Select 'NextJS' from dropdown"
echo "5. Fill in:"
echo "   • Git Repo URL"
echo "   • App Name"
echo "   • Node Version"
echo "6. Click 'Save'"
echo ""
echo "🌐 After installation:"
echo "   • Your App: https://yourdomain.com"
echo "   • Manager: https://yourdomain.com/app-manager.php"
echo "   • Password: hestia123"
echo ""
echo "💡 Tips:"
echo "   • Make sure Git repo is public or has SSH keys setup"
echo "   • Check /var/log/hestia/error.log for errors"
echo "   • PM2 logs: pm2 logs"
echo ""
echo "================================================"
