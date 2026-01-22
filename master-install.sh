#!/bin/bash
# Master installation script - runs everything in correct order

set -e

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
BLUE='\033[0;34m'
NC='\033[0m'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo -e "${BLUE}"
cat << "EOF"
╔══════════════════════════════════════════════════════════════╗
║                                                              ║
║                   GF Scanner Installer                       ║
║                                                              ║
║     ZMap → httpx → CF Filter → zgrab2 → Nuclei → NetExec   ║
║                                                              ║
╚══════════════════════════════════════════════════════════════╝
EOF
echo -e "${NC}\n"

if [ "$EUID" -ne 0 ]; then 
    echo -e "${RED}Please run as root: sudo $0${NC}"
    exit 1
fi

# Step 1: Basic system packages
echo -e "${BLUE}[1/7] Installing system packages...${NC}"
apt update
apt install -y \
    python3 python3-pip python3-venv python3-dev \
    redis-server postgresql postgresql-contrib \
    nginx git curl wget unzip \
    zmap nmap pipx \
    build-essential libssl-dev libffi-dev

# Step 2: Install Go tools
echo -e "\n${BLUE}[2/7] Installing Go-based tools (httpx, nuclei)...${NC}"

if ! command -v go &> /dev/null; then
    echo "Installing Go..."
    cd /tmp
    wget -q https://go.dev/dl/go1.21.5.linux-amd64.tar.gz
    tar -C /usr/local -xzf go1.21.5.linux-amd64.tar.gz
    export PATH=$PATH:/usr/local/go/bin
fi

export GOPATH=/root/go
export PATH=$PATH:/usr/local/go/bin:$GOPATH/bin

# Install httpx
if ! command -v httpx &> /dev/null; then
    go install -v github.com/projectdiscovery/httpx/cmd/httpx@latest
    cp $GOPATH/bin/httpx /usr/local/bin/ 2>/dev/null || true
fi

# Install nuclei
if ! command -v nuclei &> /dev/null; then
    go install -v github.com/projectdiscovery/nuclei/v3/cmd/nuclei@latest
    cp $GOPATH/bin/nuclei /usr/local/bin/ 2>/dev/null || true
fi

# Update nuclei templates
echo "Updating nuclei templates (this may take a while)..."
nuclei -update-templates -silent 2>&1 | grep -i "successfully\|updated" || echo "Templates update attempted"

# Step 3: Install zgrab2
echo -e "\n${BLUE}[3/7] Installing zgrab2...${NC}"

if [ ! -f /usr/local/bin/zgrab2 ]; then
    wget --tries=3 --timeout=30 \
        https://github.com/zmap/zgrab2/releases/download/v0.1.8/zgrab2_linux_amd64 \
        -O /usr/local/bin/zgrab2 2>/dev/null || \
    wget --tries=3 --timeout=30 \
        https://github.com/zmap/zgrab2/releases/latest/download/zgrab2_linux_amd64 \
        -O /usr/local/bin/zgrab2
    
    chmod +x /usr/local/bin/zgrab2
fi

# Step 4: Install NetExec (CrackMapExec fork)
echo -e "\n${BLUE}[4/7] Installing NetExec...${NC}"

export PIPX_HOME=/home/argentum/pipx
export PIPX_BIN_DIR=/usr/local/bin

pipx ensurepath

if ! command -v netexec &> /dev/null; then
    echo "Trying GitHub installation..."
    pipx install git+https://github.com/Pennyw0rth/NetExec.git 2>/dev/null || \
    pipx install netexec 2>/dev/null || \
    echo "NetExec installation attempted, checking..."
fi

# Create aliases
if command -v netexec &> /dev/null; then
    ln -sf "$(which netexec)" /usr/local/bin/crackmapexec 2>/dev/null || true
    ln -sf "$(which netexec)" /usr/local/bin/cme 2>/dev/null || true
elif command -v nxc &> /dev/null; then
    ln -sf "$(which nxc)" /usr/local/bin/netexec 2>/dev/null || true
    ln -sf "$(which nxc)" /usr/local/bin/crackmapexec 2>/dev/null || true
fi

# Step 5: Setup databases
echo -e "\n${BLUE}[5/7] Configuring databases...${NC}"

# PostgreSQL
systemctl start postgresql
systemctl enable postgresql

sudo -u postgres psql <<EOF 2>/dev/null || true
CREATE DATABASE scanner;
CREATE USER scanner WITH ENCRYPTED PASSWORD 'scanner';
GRANT ALL PRIVILEGES ON DATABASE scanner TO scanner;
ALTER DATABASE scanner OWNER TO scanner;
EOF

sudo -u postgres psql -d scanner <<EOF 2>/dev/null || true
GRANT ALL ON SCHEMA public TO scanner;
GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA public TO scanner;
GRANT ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA public TO scanner;
EOF

# Redis
systemctl start redis-server
systemctl enable redis-server

# Step 6: Python packages
echo -e "\n${BLUE}[6/7] Installing Python packages...${NC}"

pip3 install --break-system-packages \
    asyncio aiohttp aiofiles \
    redis psycopg2-binary \
    fastapi uvicorn websockets \
    pydantic httpx python-multipart

# Step 7: Setup scanner user and directories
echo -e "\n${BLUE}[7/7] Setting up scanner environment...${NC}"

INSTALL_DIR="/home/argentum/scanner"

# Remove old user if exists with issues
if id scanner &>/dev/null && ! groups scanner | grep -q scanner; then
    userdel -r scanner 2>/dev/null || true
fi

# Create user
if ! id scanner &>/dev/null; then
    useradd -r -s /bin/bash -d "$INSTALL_DIR" -m scanner
fi

# Create directories
mkdir -p "$INSTALL_DIR"/{output,wordlists,logs}

# Create wordlists
cat > "$INSTALL_DIR/wordlists/users.txt" <<'USERS'
root
admin
administrator
user
guest
test
mysql
postgres
ubuntu
debian
USERS

cat > "$INSTALL_DIR/wordlists/passwords.txt" <<'PASSWORDS'
123456
password
admin
root
toor
P@ssw0rd
changeme
123456789
qwerty
password123
PASSWORDS

# Create config
cat > "$INSTALL_DIR/config.json" <<'CONFIG'
{
  "zmap_rate": 10000,
  "httpx_threads": 100,
  "timeout": 5,
  "ports": ["80", "443", "8080", "8443"],
  "proxy_http": null,
  "proxy_socks5": null
}
CONFIG

chown -R scanner:scanner "$INSTALL_DIR"

# Create Python files placeholders
cat > "$INSTALL_DIR/README.txt" <<'README'
Place the following Python files in this directory:

1. orchestrator.py  - Main scanning orchestrator
2. web_panel.py     - Web dashboard
3. worker.py        - Background worker daemon

Then run:
  sudo chown scanner:scanner /home/argentum/scanner/*.py
  sudo systemctl start scanner-worker scanner-web
README

# Create systemd services
cat > /etc/systemd/system/scanner-worker.service <<'SERVICE1'
[Unit]
Description=GF Scanner Worker
After=network.target postgresql.service redis.service

[Service]
Type=simple
User=scanner
WorkingDirectory=/home/argentum/scanner
Environment="PYTHONUNBUFFERED=1"
ExecStart=/usr/bin/python3 /home/argentum/scanner/worker.py
Restart=always
RestartSec=10
StandardOutput=append:/home/argentum/scanner/logs/worker.log
StandardError=append:/home/argentum/scanner/logs/worker-error.log

[Install]
WantedBy=multi-user.target
SERVICE1

cat > /etc/systemd/system/scanner-web.service <<'SERVICE2'
[Unit]
Description=GF Scanner Web Panel
After=network.target

[Service]
Type=simple
User=scanner
WorkingDirectory=/home/argentum/scanner
ExecStart=/usr/bin/python3 -m uvicorn web_panel:app --host 0.0.0.0 --port 8000
Restart=always
RestartSec=10
StandardOutput=append:/home/argentum/scanner/logs/web.log
StandardError=append:/home/argentum/scanner/logs/web-error.log

[Install]
WantedBy=multi-user.target
SERVICE2

systemctl daemon-reload

# Nginx config
cat > /etc/nginx/sites-available/scanner <<'NGINX'
server {
    listen 80;
    server_name _;
    
    location / {
        proxy_pass http://localhost:8000;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
    }
}
NGINX

ln -sf /etc/nginx/sites-available/scanner /etc/nginx/sites-enabled/
rm -f /etc/nginx/sites-enabled/default
systemctl restart nginx 2>/dev/null || true

echo -e "\n${GREEN}╔══════════════════════════════════════════════════════════════╗${NC}"
echo -e "${GREEN}║           Installation Complete!                             ║${NC}"
echo -e "${GREEN}╚══════════════════════════════════════════════════════════════╝${NC}\n"

# Verification
echo -e "${YELLOW}Running verification...${NC}\n"

ERRORS=0

echo -n "✓ ZMap: "
zmap -V 2>&1 | head -1 || ((ERRORS++))

echo -n "✓ httpx: "
httpx -version 2>&1 | head -1 || ((ERRORS++))

echo -n "✓ Nuclei: "
nuclei -version 2>&1 | head -1 || ((ERRORS++))

echo -n "✓ zgrab2: "
zgrab2 --version 2>&1 | head -1 || ((ERRORS++))

echo -n "✓ NetExec: "
if command -v netexec &> /dev/null; then
    netexec --version 2>&1 | head -1
elif command -v crackmapexec &> /dev/null; then
    crackmapexec --version 2>&1 | head -1
else
    echo "NOT FOUND"
    ((ERRORS++))
fi

echo ""

if [ $ERRORS -eq 0 ]; then
    echo -e "${GREEN}All tools installed successfully!${NC}\n"
else
    echo -e "${YELLOW}Some tools had issues. Run test-install.sh for details.${NC}\n"
fi

echo -e "${YELLOW}Next steps:${NC}"
echo "1. Copy Python files to /home/argentum/scanner/:"
echo "   ${GREEN}sudo cp orchestrator.py web_panel.py worker.py /home/argentum/scanner/${NC}"
echo "   ${GREEN}sudo chown scanner:scanner /home/argentum/scanner/*.py${NC}"
echo ""
echo "2. Start services:"
echo "   ${GREEN}sudo systemctl start scanner-worker${NC}"
echo "   ${GREEN}sudo systemctl start scanner-web${NC}"
echo ""
echo "3. Access web panel:"
echo "   ${GREEN}http://$(hostname -I | awk '{print $1}')${NC}"
echo ""
echo "4. View logs:"
echo "   ${GREEN}sudo journalctl -u scanner-worker -f${NC}"
echo "   ${GREEN}sudo journalctl -u scanner-web -f${NC}"
echo ""
echo -e "${YELLOW}For detailed verification, run:${NC} ${GREEN}sudo ./test-install.sh${NC}"
