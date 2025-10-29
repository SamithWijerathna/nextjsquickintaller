#!/bin/bash
#
# HestiaCP Next.js Quick Install Application
# Installation Instructions:
# 1. Place this file in: /usr/local/hestia/web/src/app/WebApp/Installers/NextJS/NextJSSetup.php
# 2. Create the template in: /usr/local/hestia/install/deb/templates/web/nginx/php-fpm/NextJS.tpl
# 3. Restart HestiaCP: systemctl restart hestia
#

#==============================================================================
# PART 1: PHP Installer Class for HestiaCP UI
#==============================================================================
# Save as: /usr/local/hestia/web/src/app/WebApp/Installers/NextJS/NextJSSetup.php

cat > /tmp/NextJSSetup.php << 'PHPEOF'
<?php

namespace Hestia\WebApp\Installers\NextJS;

use Hestia\System\Util;
use Hestia\WebApp\Installers\BaseSetup as BaseSetup;

class NextJSSetup extends BaseSetup {
    
    protected $appInfo = [
        'name' => 'NextJS',
        'group' => 'framework',
        'enabled' => true,
        'version' => 'latest',
        'thumbnail' => 'nextjs-logo.png'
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
                'placeholder' => 'my-nextjs-app'
            ],
            'node_version' => [
                'type' => 'select',
                'options' => ['18', '20', '21']
            ],
            'auto_update' => [
                'type' => 'boolean',
                'value' => true
            ]
        ]
    ];

    public function install(array $options = null): bool {
        parent::install($options);
        parent::setup($options);

        $git_repo = $options['git_repo'] ?? '';
        $app_name = $options['app_name'] ?? 'nextjs-app';
        $node_version = $options['node_version'] ?? '20';
        $auto_update = $options['auto_update'] ?? true;

        if (empty($git_repo)) {
            throw new \Exception('Git repository URL is required');
        }

        // Get user and domain info
        $user = $this->appcontext->user();
        $domain = $this->appcontext->domain();
        
        // Set paths
        $app_dir = "/home/$user/web/$domain/nextjs";
        $public_dir = "/home/$user/web/$domain/public_html";
        
        // Install Node.js if not present
        $this->installNodeJS($node_version);
        
        // Find available port
        $port = $this->findAvailablePort();
        
        // Create application directory
        if (!is_dir($app_dir)) {
            mkdir($app_dir, 0755, true);
            chown($app_dir, $user);
            chgrp($app_dir, $user);
        }
        
        // Clone repository
        $this->runCommand("sudo -u $user git clone '$git_repo' '$app_dir'");
        
        // Install dependencies
        $this->runCommand("cd '$app_dir' && sudo -u $user npm install");
        
        // Build application
        $this->runCommand("cd '$app_dir' && sudo -u $user npm run build");
        
        // Create PM2 ecosystem config
        $this->createPM2Config($app_dir, $app_name, $port, $user);
        
        // Create management scripts
        $this->createManagementScripts($app_dir, $user);
        
        // Create web interface
        $this->createWebInterface($public_dir, $app_dir, $user);
        
        // Start application
        $this->runCommand("cd '$app_dir' && sudo -u $user pm2 start ecosystem.config.js");
        $this->runCommand("sudo -u $user pm2 save");
        
        // Setup PM2 startup
        $this->runCommand("sudo -u $user pm2 startup systemd -u $user --hp /home/$user");
        
        // Configure Nginx
        $this->configureNginx($domain, $port);
        
        // Setup auto-update if enabled
        if ($auto_update) {
            $this->setupAutoUpdate($user, $app_dir);
        }
        
        // Store configuration
        $this->appcontext->setConfiguration([
            'app_name' => $app_name,
            'git_repo' => $git_repo,
            'port' => $port,
            'node_version' => $node_version,
            'auto_update' => $auto_update
        ]);

        return true;
    }

    private function installNodeJS($version) {
        if (!$this->commandExists('node')) {
            $this->runCommand("curl -fsSL https://deb.nodesource.com/setup_$version.x | bash -");
            $this->runCommand("apt-get install -y nodejs");
        }
        
        if (!$this->commandExists('pm2')) {
            $this->runCommand("npm install -g pm2");
        }
    }

    private function findAvailablePort($start = 3000) {
        for ($port = $start; $port < 4000; $port++) {
            $result = shell_exec("netstat -tuln | grep ':$port '");
            if (empty($result)) {
                return $port;
            }
        }
        return 3000;
    }

    private function createPM2Config($app_dir, $app_name, $port, $user) {
        $config = <<<EOF
module.exports = {
  apps: [{
    name: '$app_name',
    script: 'node_modules/.bin/next',
    args: 'start',
    cwd: '$app_dir',
    instances: 1,
    exec_mode: 'cluster',
    autorestart: true,
    watch: false,
    max_memory_restart: '1G',
    env: {
      NODE_ENV: 'production',
      PORT: $port
    },
    error_file: '$app_dir/logs/error.log',
    out_file: '$app_dir/logs/out.log',
    log_date_format: 'YYYY-MM-DD HH:mm:ss Z'
  }]
};
EOF;
        
        file_put_contents("$app_dir/ecosystem.config.js", $config);
        chown("$app_dir/ecosystem.config.js", $user);
        
        if (!is_dir("$app_dir/logs")) {
            mkdir("$app_dir/logs", 0755, true);
            chown("$app_dir/logs", $user);
        }
    }

    private function createManagementScripts($app_dir, $user) {
        $scripts = [
            'start.sh' => "#!/bin/bash\ncd \"$app_dir\"\npm2 start ecosystem.config.js\npm2 save",
            'stop.sh' => "#!/bin/bash\ncd \"$app_dir\"\npm2 stop ecosystem.config.js",
            'restart.sh' => "#!/bin/bash\ncd \"$app_dir\"\npm2 restart ecosystem.config.js",
            'update.sh' => "#!/bin/bash\ncd \"$app_dir\"\ngit fetch origin\nLOCAL=\$(git rev-parse HEAD)\nREMOTE=\$(git rev-parse origin/\$(git rev-parse --abbrev-ref HEAD))\nif [ \$LOCAL = \$REMOTE ]; then\n  echo 'Already up to date.'\n  exit 0\nfi\ngit pull\nnpm install\nnpm run build\npm2 restart ecosystem.config.js\necho 'Update complete!'",
            'build.sh' => "#!/bin/bash\ncd \"$app_dir\"\nnpm run build 2>&1 | tee logs/build.log",
            'logs.sh' => "#!/bin/bash\ncd \"$app_dir\"\npm2 logs",
            'status.sh' => "#!/bin/bash\ncd \"$app_dir\"\npm2 status"
        ];
        
        foreach ($scripts as $name => $content) {
            file_put_contents("$app_dir/$name", $content);
            chmod("$app_dir/$name", 0755);
            chown("$app_dir/$name", $user);
        }
    }

    private function createWebInterface($public_dir, $app_dir, $user) {
        // Copy the web interface PHP file
        $interface_content = file_get_contents(__DIR__ . '/manager-interface.php');
        $interface_content = str_replace('{{APP_DIR}}', $app_dir, $interface_content);
        file_put_contents("$public_dir/app-manager.php", $interface_content);
        chown("$public_dir/app-manager.php", $user);
    }

    private function configureNginx($domain, $port) {
        // Use HestiaCP's template system
        $nginx_conf = "/etc/nginx/conf.d/domains/$domain.conf";
        
        // Create include file for Next.js proxy
        $proxy_conf = "/etc/nginx/conf.d/domains/$domain.nextjs_proxy.inc";
        
        $proxy_content = <<<NGINX
location / {
    proxy_pass http://127.0.0.1:$port;
    proxy_http_version 1.1;
    proxy_set_header Upgrade \$http_upgrade;
    proxy_set_header Connection 'upgrade';
    proxy_set_header Host \$host;
    proxy_set_header X-Real-IP \$remote_addr;
    proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
    proxy_set_header X-Forwarded-Proto \$scheme;
    proxy_cache_bypass \$http_upgrade;
    proxy_read_timeout 300s;
    proxy_connect_timeout 75s;
}

location /app-manager.php {
    proxy_pass http://127.0.0.1:$port;
    proxy_http_version 1.1;
}

location /_next/ {
    proxy_pass http://127.0.0.1:$port;
    proxy_http_version 1.1;
    proxy_cache_bypass \$http_upgrade;
}

location /api/ {
    proxy_pass http://127.0.0.1:$port;
    proxy_http_version 1.1;
    proxy_set_header Upgrade \$http_upgrade;
    proxy_set_header Connection 'upgrade';
    proxy_cache_bypass \$http_upgrade;
}
NGINX;

        file_put_contents($proxy_conf, $proxy_content);
        
        // Reload Nginx
        $this->runCommand("systemctl reload nginx");
    }

    private function setupAutoUpdate($user, $app_dir) {
        // Create cron job for auto-update (daily at 3 AM)
        $cron_job = "0 3 * * * cd $app_dir && ./update.sh >> logs/auto-update.log 2>&1";
        $this->runCommand("(crontab -u $user -l 2>/dev/null; echo '$cron_job') | crontab -u $user -");
    }

    private function commandExists($cmd) {
        $result = shell_exec("which $cmd");
        return !empty($result);
    }

    private function runCommand($cmd) {
        exec($cmd . " 2>&1", $output, $return_var);
        if ($return_var !== 0) {
            throw new \Exception("Command failed: $cmd\n" . implode("\n", $output));
        }
        return $output;
    }
}
PHPEOF

#==============================================================================
# PART 2: Nginx Template for HestiaCP
#==============================================================================
# Save as: /usr/local/hestia/data/templates/web/nginx/php-fpm/NextJS.tpl

cat > /tmp/NextJS.tpl << 'NGINXEOF'
server {
    listen      %ip%:%web_port%;
    server_name %domain_idn% %alias_idn%;
    root        %docroot%;
    index       index.php index.html index.htm;
    access_log  /var/log/nginx/domains/%domain%.log combined;
    access_log  /var/log/nginx/domains/%domain%.bytes bytes;
    error_log   /var/log/nginx/domains/%domain%.error.log error;

    include %home%/%user%/conf/web/%domain%/nginx.forcessl.conf*;

    # Next.js proxy configuration
    location / {
        proxy_pass http://127.0.0.1:%backend_port%;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection 'upgrade';
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_cache_bypass $http_upgrade;
        proxy_read_timeout 300s;
        proxy_connect_timeout 75s;
    }

    # Next.js static files
    location /_next/ {
        proxy_pass http://127.0.0.1:%backend_port%;
        proxy_http_version 1.1;
        proxy_cache_bypass $http_upgrade;
    }

    # Next.js API routes
    location /api/ {
        proxy_pass http://127.0.0.1:%backend_port%;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection 'upgrade';
        proxy_cache_bypass $http_upgrade;
    }

    # App manager interface
    location /app-manager.php {
        alias %sdocroot%/app-manager.php;
        include %home%/%user%/conf/web/%domain%/nginx.hsts.conf*;
        
        location ~ \.php$ {
            try_files $uri =404;
            fastcgi_pass %backend_lsnr%;
            fastcgi_index index.php;
            fastcgi_param SCRIPT_FILENAME $request_filename;
            include /etc/nginx/fastcgi_params;
        }
    }

    location /error/ {
        alias %home%/%user%/web/%domain%/document_errors/;
    }

    location ~ /\.(?!well-known\/) {
        deny all;
        return 404;
    }

    location /vstats/ {
        alias   %home%/%user%/web/%domain%/stats/;
        include %home%/%user%/web/%domain%/stats/auth.conf*;
    }

    include %home%/%user%/conf/web/%domain%/nginx.conf_*;
}
NGINXEOF

#==============================================================================
# PART 3: SSL Template
#==============================================================================
# Save as: /usr/local/hestia/data/templates/web/nginx/php-fpm/NextJS.stpl

cat > /tmp/NextJS.stpl << 'SSLNGINXEOF'
server {
    listen      %ip%:%web_ssl_port% ssl;
    server_name %domain_idn% %alias_idn%;
    root        %sdocroot%;
    index       index.php index.html index.htm;
    access_log  /var/log/nginx/domains/%domain%.log combined;
    access_log  /var/log/nginx/domains/%domain%.bytes bytes;
    error_log   /var/log/nginx/domains/%domain%.error.log error;

    ssl_certificate     %ssl_pem%;
    ssl_certificate_key %ssl_key%;
    ssl_stapling on;
    ssl_stapling_verify on;

    include %home%/%user%/conf/web/%domain%/nginx.hsts.conf*;

    # Next.js proxy configuration
    location / {
        proxy_pass http://127.0.0.1:%backend_port%;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection 'upgrade';
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_cache_bypass $http_upgrade;
        proxy_read_timeout 300s;
        proxy_connect_timeout 75s;
    }

    location /_next/ {
        proxy_pass http://127.0.0.1:%backend_port%;
        proxy_http_version 1.1;
        proxy_cache_bypass $http_upgrade;
    }

    location /api/ {
        proxy_pass http://127.0.0.1:%backend_port%;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection 'upgrade';
        proxy_cache_bypass $http_upgrade;
    }

    location /app-manager.php {
        alias %sdocroot%/app-manager.php;
        
        location ~ \.php$ {
            try_files $uri =404;
            fastcgi_pass %backend_lsnr%;
            fastcgi_index index.php;
            fastcgi_param SCRIPT_FILENAME $request_filename;
            include /etc/nginx/fastcgi_params;
        }
    }

    location /error/ {
        alias %home%/%user%/web/%domain%/document_errors/;
    }

    location ~ /\.(?!well-known\/) {
        deny all;
        return 404;
    }

    location /vstats/ {
        alias   %home%/%user%/web/%domain%/stats/;
        include %home%/%user%/web/%domain%/stats/auth.conf*;
    }

    include %home%/%user%/conf/web/%domain%/nginx.ssl.conf_*;
}
SSLNGINXEOF

#==============================================================================
# PART 4: Manager Interface Template
#==============================================================================
# Save as: /usr/local/hestia/web/src/app/WebApp/Installers/NextJS/manager-interface.php

cat > /tmp/manager-interface.php << 'MANAGEREOF'
<?php
/**
 * HestiaCP Next.js App Manager Interface
 * This file is placed in the public_html directory
 */

$APP_DIR = '{{APP_DIR}}';
$APP_NAME = basename($APP_DIR);

session_start();

// Simple authentication (integrate with HestiaCP auth if needed)
$PASSWORD = getenv('HESTIA_APP_MANAGER_PASSWORD') ?: 'changeme123';

if (!isset($_SESSION['authenticated'])) {
    if (isset($_POST['password']) && $_POST['password'] === $PASSWORD) {
        $_SESSION['authenticated'] = true;
    } else {
        showLoginForm();
        exit;
    }
}

// Handle AJAX actions
if (isset($_GET['action'])) {
    handleAction($_GET['action']);
    exit;
}

// Show main interface
showInterface();

function handleAction($action) {
    global $APP_DIR;
    $output = '';
    
    switch ($action) {
        case 'start':
            $output = shell_exec("cd $APP_DIR && ./start.sh 2>&1");
            break;
        case 'stop':
            $output = shell_exec("cd $APP_DIR && ./stop.sh 2>&1");
            break;
        case 'restart':
            $output = shell_exec("cd $APP_DIR && ./restart.sh 2>&1");
            break;
        case 'update':
            $output = shell_exec("cd $APP_DIR && ./update.sh 2>&1");
            break;
        case 'build':
            $output = shell_exec("cd $APP_DIR && ./build.sh 2>&1");
            break;
        case 'status':
            $output = shell_exec("cd $APP_DIR && pm2 jlist 2>&1");
            break;
        case 'logs':
            $output = shell_exec("cd $APP_DIR && tail -n 100 logs/out.log 2>&1");
            break;
        case 'errors':
            $output = shell_exec("cd $APP_DIR && tail -n 100 logs/error.log 2>&1");
            break;
        case 'build-logs':
            $output = shell_exec("cd $APP_DIR && tail -n 100 logs/build.log 2>&1");
            break;
        case 'git-status':
            $output = shell_exec("cd $APP_DIR && git status 2>&1");
            break;
        case 'logout':
            session_destroy();
            header('Location: ' . $_SERVER['PHP_SELF']);
            exit;
    }
    
    header('Content-Type: application/json');
    echo json_encode(['output' => $output ?: 'Command executed']);
}

function showLoginForm() {
    ?>
    <!DOCTYPE html>
    <html lang="en">
    <head>
        <meta charset="UTF-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <title>Next.js App Manager - Login</title>
        <style>
            * { margin: 0; padding: 0; box-sizing: border-box; }
            body {
                font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Oxygen, Ubuntu, sans-serif;
                background: linear-gradient(135deg, #667eea 0%, #764ba2 100%);
                display: flex;
                align-items: center;
                justify-content: center;
                min-height: 100vh;
            }
            .login-container {
                background: white;
                padding: 40px;
                border-radius: 10px;
                box-shadow: 0 10px 40px rgba(0,0,0,0.2);
                max-width: 400px;
                width: 100%;
            }
            h2 { margin-bottom: 20px; color: #2d3748; text-align: center; }
            input {
                width: 100%;
                padding: 12px;
                margin: 10px 0;
                border: 2px solid #e2e8f0;
                border-radius: 5px;
                font-size: 14px;
            }
            input:focus {
                outline: none;
                border-color: #667eea;
            }
            button {
                width: 100%;
                padding: 12px;
                background: #667eea;
                color: white;
                border: none;
                border-radius: 5px;
                font-size: 16px;
                font-weight: 600;
                cursor: pointer;
                margin-top: 10px;
            }
            button:hover {
                background: #5568d3;
            }
        </style>
    </head>
    <body>
        <div class="login-container">
            <h2>🚀 Next.js App Manager</h2>
            <form method="POST">
                <input type="password" name="password" placeholder="Enter password" required autofocus>
                <button type="submit">Login</button>
            </form>
        </div>
    </body>
    </html>
    <?php
}

function showInterface() {
    global $APP_DIR, $APP_NAME;
    ?>
    <!DOCTYPE html>
    <html lang="en">
    <head>
        <meta charset="UTF-8">
        <meta name="viewport" content="width=device-width, initial-scale=1.0">
        <title>Next.js App Manager - <?php echo htmlspecialchars($APP_NAME); ?></title>
        <style>
            * { margin: 0; padding: 0; box-sizing: border-box; }
            body {
                font-family: -apple-system, BlinkMacSystemFont, 'Segoe UI', Roboto, Oxygen, Ubuntu, sans-serif;
                background: #f5f5f5;
                padding: 20px;
            }
            .container {
                max-width: 1400px;
                margin: 0 auto;
                background: white;
                border-radius: 10px;
                box-shadow: 0 2px 10px rgba(0,0,0,0.1);
                overflow: hidden;
            }
            .header {
                background: linear-gradient(135deg, #667eea 0%, #764ba2 100%);
                color: white;
                padding: 30px;
            }
            .header h1 { margin-bottom: 5px; font-size: 28px; }
            .header p { opacity: 0.9; }
            .controls {
                display: grid;
                grid-template-columns: repeat(auto-fit, minmax(140px, 1fr));
                gap: 10px;
                padding: 20px;
                background: #f7fafc;
                border-bottom: 2px solid #e2e8f0;
            }
            button {
                padding: 12px 16px;
                border: none;
                border-radius: 6px;
                cursor: pointer;
                font-size: 14px;
                font-weight: 600;
                transition: all 0.2s;
                display: flex;
                align-items: center;
                justify-content: center;
                gap: 6px;
            }
            button:hover { transform: translateY(-2px); box-shadow: 0 4px 12px rgba(0,0,0,0.15); }
            button:active { transform: translateY(0); }
            .btn-success { background: #48bb78; color: white; }
            .btn-danger { background: #f56565; color: white; }
            .btn-warning { background: #ed8936; color: white; }
            .btn-info { background: #4299e1; color: white; }
            .btn-primary { background: #667eea; color: white; }
            .btn-secondary { background: #718096; color: white; }
            .section {
                padding: 25px;
                border-bottom: 1px solid #e2e8f0;
            }
            .section h2 {
                margin-bottom: 15px;
                color: #2d3748;
                font-size: 20px;
                display: flex;
                align-items: center;
                gap: 10px;
            }
            .output {
                background: #1a202c;
                color: #e2e8f0;
                padding: 20px;
                border-radius: 6px;
                font-family: 'Monaco', 'Menlo', 'Ubuntu Mono', monospace;
                font-size: 13px;
                line-height: 1.6;
                max-height: 500px;
                overflow-y: auto;
                white-space: pre-wrap;
                word-break: break-all;
            }
            .status-indicator {
                display: inline-block;
                width: 12px;
                height: 12px;
                border-radius: 50%;
                margin-right: 8px;
                animation: pulse 2s infinite;
            }
            .status-online { background: #48bb78; }
            .status-offline { background: #f56565; }
            @keyframes pulse {
                0%, 100% { opacity: 1; }
                50% { opacity: 0.5; }
            }
            .loading {
                display: inline-block;
                width: 18px;
                height: 18px;
                border: 3px solid #f3f3f3;
                border-top: 3px solid #667eea;
                border-radius: 50%;
                animation: spin 1s linear infinite;
            }
            @keyframes spin {
                0% { transform: rotate(0deg); }
                100% { transform: rotate(360deg); }
            }
            .tabs {
                display: flex;
                gap: 5px;
                margin-bottom: 15px;
                flex-wrap: wrap;
            }
            .tab {
                padding: 10px 20px;
                background: #edf2f7;
                border: none;
                cursor: pointer;
                border-radius: 6px 6px 0 0;
                font-weight: 600;
                transition: all 0.2s;
            }
            .tab:hover { background: #e2e8f0; }
            .tab.active {
                background: #667eea;
                color: white;
            }
            .tab-content {
                display: none;
            }
            .tab-content.active {
                display: block;
            }
            .grid-2 {
                display: grid;
                grid-template-columns: repeat(auto-fit, minmax(300px, 1fr));
                gap: 20px;
            }
            @media (max-width: 768px) {
                .controls {
                    grid-template-columns: repeat(2, 1fr);
                }
                .grid-2 {
                    grid-template-columns: 1fr;
                }
            }
        </style>
    </head>
    <body>
        <div class="container">
            <div class="header">
                <h1>🚀 Next.js Application Manager</h1>
                <p>Manage and monitor your Next.js deployment</p>
            </div>

            <div class="controls">
                <button class="btn-success" onclick="executeAction('start')">▶️ Start</button>
                <button class="btn-danger" onclick="executeAction('stop')">⏹️ Stop</button>
                <button class="btn-warning" onclick="executeAction('restart')">🔄 Restart</button>
                <button class="btn-info" onclick="executeAction('build')">🔨 Build</button>
                <button class="btn-primary" onclick="executeAction('update')">⬆️ Update</button>
                <button class="btn-info" onclick="executeAction('status')">📊 Status</button>
                <button class="btn-secondary" onclick="executeAction('logout')">🚪 Logout</button>
            </div>

            <div class="section">
                <h2><span class="status-indicator status-online"></span>Application Status</h2>
                <div class="output" id="status-output">Loading status...</div>
            </div>

            <div class="section">
                <h2>📦 Git Repository Status</h2>
                <div class="output" id="git-output">Loading git status...</div>
            </div>

            <div class="section">
                <h2>📋 Application Logs</h2>
                <div class="tabs">
                    <button class="tab active" onclick="showTab('logs')">📄 Output Logs</button>
                    <button class="tab" onclick="showTab('errors')">❌ Error Logs</button>
                    <button class="tab" onclick="showTab('build-logs')">🔨 Build Logs</button>
                </div>
                <div id="logs" class="tab-content active">
                    <div class="output" id="logs-output">Loading logs...</div>
                </div>
                <div id="errors" class="tab-content">
                    <div class="output" id="errors-output">Loading error logs...</div>
                </div>
                <div id="build-logs" class="tab-content">
                    <div class="output" id="build-logs-output">Loading build logs...</div>
                </div>
            </div>

            <div class="section">
                <h2>⚡ Command Output</h2>
                <div class="output" id="command-output">Ready to execute commands...</div>
            </div>
        </div>

        <script>
            function executeAction(action) {
                const outputEl = document.getElementById('command-output');
                outputEl.innerHTML = '<div class="loading"></div> Executing ' + action + '...';
                
                fetch('?action=' + action)
                    .then(r => r.json())
                    .then(data => {
                        outputEl.textContent = data.output || 'Command executed successfully';
                        if (action === 'status') {
                            document.getElementById('status-output').textContent = data.output;
                        }
                        if (action === 'update') {
                            loadGitStatus();
                            setTimeout(() => loadStatus(), 2000);
                        }
                        if (action === 'build') {
                            setTimeout(() => loadLogs('build-logs'), 1000);
                        }
                        if (['start', 'stop', 'restart'].includes(action)) {
                            setTimeout(() => loadStatus(), 1000);
                        }
                    })
                    .catch(err => {
                        outputEl.textContent = 'Error: ' + err.message;
                    });
            }

            function loadStatus() {
                executeActionSilent('status', 'status-output');
            }

            function loadGitStatus() {
                executeActionSilent('git-status', 'git-output');
            }

            function loadLogs(type) {
                executeActionSilent(type, type + '-output');
            }

            function executeActionSilent(action, targetId) {
                fetch('?action=' + action)
                    .then(r => r.json())
                    .then(data => {
                        document.getElementById(targetId).textContent = data.output || 'No output available';
                    })
                    .catch(err => {
                        document.getElementById(targetId).textContent = 'Error loading: ' + err.message;
                    });
            }

            function showTab(tabName) {
                document.querySelectorAll('.tab').forEach(t => t.classList.remove('active'));
                document.querySelectorAll('.tab-content').forEach(c => c.classList.remove('active'));
                event.target.classList.add('active');
                document.getElementById(tabName).classList.add('active');
                
                if (tabName === 'logs') loadLogs('logs');
                if (tabName === 'errors') loadLogs('errors');
                if (tabName === 'build-logs') loadLogs('build-logs');
            }

            // Auto-refresh every 5 seconds
            setInterval(() => {
                loadStatus();
                loadGitStatus();
                const activeTab = document.querySelector('.tab-content.active').id;
                loadLogs(activeTab);
            }, 5000);

            // Initial load
            loadStatus();
            loadGitStatus();
            loadLogs('logs');
        </script>
    </body>
    </html>
    <?php
}
?>
MANAGEREOF

#==============================================================================
# PART 5: Installation Script
#==============================================================================

echo "================================================"
echo "HestiaCP Next.js Quick Installer Setup"
echo "================================================"
echo ""
echo "This script will install the Next.js Quick Install App for HestiaCP"
echo ""

# Create necessary directories
echo "📁 Creating directories..."
mkdir -p /usr/local/hestia/web/src/app/WebApp/Installers/NextJS
mkdir -p /usr/local/hestia/data/templates/web/nginx/php-fpm
mkdir -p /usr/local/hestia/web/images/webapp/logos

# Copy files to correct locations
echo "📝 Installing PHP installer class..."
cp /tmp/NextJSSetup.php /usr/local/hestia/web/src/app/WebApp/Installers/NextJS/NextJSSetup.php

echo "📝 Installing manager interface..."
cp /tmp/manager-interface.php /usr/local/hestia/web/src/app/WebApp/Installers/NextJS/manager-interface.php

echo "🔧 Installing Nginx templates..."
cp /tmp/NextJS.tpl /usr/local/hestia/data/templates/web/nginx/php-fpm/NextJS.tpl
cp /tmp/NextJS.stpl /usr/local/hestia/data/templates/web/nginx/php-fpm/NextJS.stpl

# Download Next.js logo
echo "🖼️  Downloading Next.js logo..."
wget -q -O /usr/local/hestia/web/images/webapp/logos/nextjs-logo.png https://raw.githubusercontent.com/vercel/next.js/canary/docs/public/static/images/nextjs-logo.png 2>/dev/null || echo "Logo download failed (optional)"

# Set permissions
echo "🔒 Setting permissions..."
chmod 644 /usr/local/hestia/web/src/app/WebApp/Installers/NextJS/*.php
chmod 644 /usr/local/hestia/data/templates/web/nginx/php-fpm/NextJS.*

# Register the app in HestiaCP
echo "📋 Registering app in HestiaCP..."
cat >> /usr/local/hestia/web/src/app/WebApp/config.php << 'CONFIGEOF'

// Next.js Quick Install App
$apps['nextjs'] = [
    'name' => 'Next.js',
    'installer' => 'NextJS\\NextJSSetup',
    'category' => 'framework',
    'enabled' => true,
    'icon' => 'nextjs-logo.png'
];
CONFIGEOF

# Clean up temp files
echo "🧹 Cleaning up..."
rm -f /tmp/NextJSSetup.php /tmp/manager-interface.php /tmp/NextJS.tpl /tmp/NextJS.stpl

# Restart HestiaCP
echo "🔄 Restarting HestiaCP..."
systemctl restart hestia

echo ""
echo "================================================"
echo "✅ Installation Complete!"
echo "================================================"
echo ""
echo "Next.js Quick Install App has been added to HestiaCP!"
echo ""
echo "📝 How to use:"
echo "1. Go to HestiaCP Web Interface"
echo "2. Navigate to Web > Your Domain"
echo "3. Click 'Quick Install App'"
echo "4. Select 'Next.js' from the list"
echo "5. Fill in the required fields:"
echo "   - Git Repository URL"
echo "   - App Name"
echo "   - Node Version (18/20/21)"
echo "   - Enable Auto-Update"
echo "6. Click 'Install'"
echo ""
echo "🌐 After installation, access:"
echo "   - Your App: https://yourdomain.com"
echo "   - Manager Interface: https://yourdomain.com/app-manager.php"
echo ""
echo "🔐 Default Manager Password: changeme123"
echo "   (Change this in the web interface or set HESTIA_APP_MANAGER_PASSWORD env var)"
echo ""
echo "================================================"