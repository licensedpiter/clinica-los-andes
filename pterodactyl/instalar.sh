#!/bin/bash
# Instala Pterodactyl (panel + Wings) en Ubuntu 24.04, sin intervención, siguiendo la guía oficial
# (pterodactyl.io). Se ejecuta en la VM con "az vm run-command". Idempotente en lo posible.
# Uso: instalar.sh <FQDN>
set -euo pipefail
FQDN="$1"
export DEBIAN_FRONTEND=noninteractive COMPOSER_ALLOW_SUPERUSER=1
paso() { echo "== $(date +%H:%M:%S) $*"; }

if [ -f /var/www/pterodactyl/.instalado ]; then paso "Ya estaba instalado"; systemctl --no-pager is-active nginx wings pteroq || true; exit 0; fi

paso "Paquetes base y repositorios (PHP 8.3, Redis)"
apt-get update -q
apt-get install -yq software-properties-common curl apt-transport-https ca-certificates gnupg lsb-release
LC_ALL=C.UTF-8 add-apt-repository -y ppa:ondrej/php
curl -fsSL https://packages.redis.io/gpg | gpg --dearmor --yes -o /usr/share/keyrings/redis-archive-keyring.gpg
echo "deb [signed-by=/usr/share/keyrings/redis-archive-keyring.gpg] https://packages.redis.io/deb $(lsb_release -cs) main" > /etc/apt/sources.list.d/redis.list
apt-get update -q
apt-get install -yq php8.3 php8.3-{common,cli,gd,mysql,mbstring,bcmath,xml,fpm,curl,zip} mariadb-server nginx tar unzip git redis-server certbot cron

paso "Composer y archivos del panel"
curl -sS https://getcomposer.org/installer | php -- --install-dir=/usr/local/bin --filename=composer
mkdir -p /var/www/pterodactyl && cd /var/www/pterodactyl
curl -sSLo panel.tar.gz https://github.com/pterodactyl/panel/releases/latest/download/panel.tar.gz
tar -xzf panel.tar.gz && rm panel.tar.gz
chmod -R 755 storage/* bootstrap/cache/

paso "Base de datos local (la contraseña se genera aquí y no se muestra)"
DBPASS=$(openssl rand -hex 24)
mysql -u root -e "CREATE USER IF NOT EXISTS 'pterodactyl'@'127.0.0.1' IDENTIFIED BY '$DBPASS'; ALTER USER 'pterodactyl'@'127.0.0.1' IDENTIFIED BY '$DBPASS'; CREATE DATABASE IF NOT EXISTS panel; GRANT ALL PRIVILEGES ON panel.* TO 'pterodactyl'@'127.0.0.1' WITH GRANT OPTION; FLUSH PRIVILEGES;"

paso "Configuración del panel"
cp -n .env.example .env
composer install --no-dev --optimize-autoloader --no-interaction -q
php artisan key:generate --force
php artisan p:environment:setup -n --author="admin@$FQDN" --url="https://$FQDN" --timezone=America/La_Paz \
  --cache=redis --session=redis --queue=redis --redis-host=127.0.0.1 --redis-pass=null --redis-port=6379 \
  --settings-ui=true --telemetry=false
php artisan p:environment:database -n --host=127.0.0.1 --port=3306 --database=panel --username=pterodactyl --password="$DBPASS"
php artisan migrate --seed --force
chown -R www-data:www-data /var/www/pterodactyl/*
(crontab -l 2>/dev/null | grep -v pterodactyl; echo "* * * * * php /var/www/pterodactyl/artisan schedule:run >> /dev/null 2>&1") | crontab -

cat > /etc/systemd/system/pteroq.service <<'S'
[Unit]
Description=Pterodactyl Queue Worker
After=redis-server.service
[Service]
User=www-data
Group=www-data
Restart=always
ExecStart=/usr/bin/php /var/www/pterodactyl/artisan queue:work --queue=high,standard,low --sleep=3 --tries=3
StartLimitInterval=180
StartLimitBurst=30
RestartSec=5s
[Install]
WantedBy=multi-user.target
S
systemctl enable --now redis-server pteroq

paso "Certificado HTTPS de Let's Encrypt para $FQDN"
systemctl stop nginx
certbot certonly --standalone -d "$FQDN" --agree-tos --register-unsafely-without-email -n
rm -f /etc/nginx/sites-enabled/default
cat > /etc/nginx/sites-available/pterodactyl.conf <<S
server {
    listen 80;
    server_name $FQDN;
    return 301 https://\$server_name\$request_uri;
}
server {
    listen 443 ssl http2;
    server_name $FQDN;
    root /var/www/pterodactyl/public;
    index index.php;
    access_log /var/log/nginx/pterodactyl.app-access.log;
    error_log  /var/log/nginx/pterodactyl.app-error.log error;
    client_max_body_size 100m;
    client_body_timeout 120s;
    sendfile off;
    ssl_certificate /etc/letsencrypt/live/$FQDN/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/$FQDN/privkey.pem;
    ssl_session_cache shared:SSL:10m;
    ssl_protocols TLSv1.2 TLSv1.3;
    ssl_prefer_server_ciphers on;
    add_header X-Content-Type-Options nosniff;
    add_header X-XSS-Protection "1; mode=block";
    add_header X-Robots-Tag none;
    add_header Content-Security-Policy "frame-ancestors 'self'";
    add_header X-Frame-Options DENY;
    add_header Referrer-Policy same-origin;
    location / { try_files \$uri \$uri/ /index.php?\$query_string; }
    location ~ \.php\$ {
        fastcgi_split_path_info ^(.+\.php)(/.+)\$;
        fastcgi_pass unix:/run/php/php8.3-fpm.sock;
        fastcgi_index index.php;
        include fastcgi_params;
        fastcgi_param PHP_VALUE "upload_max_filesize = 100M \n post_max_size=100M";
        fastcgi_param SCRIPT_FILENAME \$document_root\$fastcgi_script_name;
        fastcgi_param HTTP_PROXY "";
        fastcgi_intercept_errors off;
        fastcgi_buffer_size 16k;
        fastcgi_buffers 4 16k;
        fastcgi_connect_timeout 300;
        fastcgi_send_timeout 300;
        fastcgi_read_timeout 300;
    }
    location ~ /\.ht { deny all; }
}
S
ln -sf /etc/nginx/sites-available/pterodactyl.conf /etc/nginx/sites-enabled/pterodactyl.conf
nginx -t && systemctl enable --now nginx && systemctl restart nginx

paso "Docker y Wings"
command -v docker >/dev/null || curl -sSL https://get.docker.com/ | CHANNEL=stable bash
systemctl enable --now docker
mkdir -p /etc/pterodactyl
curl -sSLo /usr/local/bin/wings "https://github.com/pterodactyl/wings/releases/latest/download/wings_linux_$([[ "$(uname -m)" == "x86_64" ]] && echo amd64 || echo arm64)"
chmod u+x /usr/local/bin/wings

paso "Ubicación, nodo y puertos para servidores de juego (25565-25575)"
cd /var/www/pterodactyl
php artisan p:location:make -n --short=cl --long="Chile Central"
LOC=$(mysql -N -u root panel -e "SELECT id FROM locations WHERE short='cl' LIMIT 1")
php artisan p:node:make -n --name=nodo-1 --description="VM Azure chilecentral" --locationId="$LOC" --fqdn="$FQDN" \
  --public=1 --scheme=https --proxy=0 --maintenance=0 --maxMemory=6144 --overallocateMemory=0 \
  --maxDisk=40000 --overallocateDisk=0 --uploadSize=100 --daemonListeningPort=8080 --daemonSFTPPort=2022 \
  --daemonBase=/var/lib/pterodactyl/volumes
NODO=$(mysql -N -u root panel -e "SELECT id FROM nodes WHERE name='nodo-1' LIMIT 1")
IPPUB=$(curl -s https://api.ipify.org || true)
for P in $(seq 25565 25575); do
  mysql -u root panel -e "INSERT IGNORE INTO allocations (node_id, ip, ip_alias, port, created_at, updated_at) VALUES ($NODO, '0.0.0.0', '$IPPUB', $P, NOW(), NOW());"
done
php artisan p:node:configuration "$NODO" > /etc/pterodactyl/config.yml
chmod 600 /etc/pterodactyl/config.yml

cat > /etc/systemd/system/wings.service <<'S'
[Unit]
Description=Pterodactyl Wings Daemon
After=docker.service
Requires=docker.service
PartOf=docker.service
[Service]
User=root
WorkingDirectory=/etc/pterodactyl
LimitNOFILE=4096
PIDFile=/var/run/wings/daemon.pid
ExecStart=/usr/local/bin/wings
Restart=on-failure
StartLimitInterval=180
StartLimitBurst=30
RestartSec=5s
[Install]
WantedBy=multi-user.target
S
systemctl daemon-reload
systemctl enable --now wings
sleep 10
touch /var/www/pterodactyl/.instalado

paso "Estado final"
systemctl --no-pager is-active nginx php8.3-fpm mariadb redis-server pteroq docker wings
curl -s -o /dev/null -w "Panel HTTPS: %{http_code}\n" "https://$FQDN/auth/login"
php artisan --version
