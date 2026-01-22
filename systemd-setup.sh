#!/bin/bash
# Setup systemd services for scanner daemons

set -e

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

echo -e "${GREEN}=== Scanner Daemon Setup ===${NC}\n"

# Check if running as root
if [ "$EUID" -ne 0 ]; then 
    echo -e "${RED}Please run as root (sudo)${NC}"
    exit 1
fi

# Variables
INSTALL_DIR="/home/argentum/opt/scanner"
USER="scanner"
GROUP="scanner"

# Create user
echo -e "${YELLOW}[1/6] Creating system user...${NC}"
if ! id "$USER" &>/dev/null; then
    useradd -r -s /bin/bash -d "$INSTALL_DIR" -m "$USER"
    echo -e "${GREEN}✓ User created${NC}"
else
    echo -e "${GREEN}✓ User already exists${NC}"
fi

# Create directories
echo -e "${YELLOW}[2/6] Creating directories...${NC}"
mkdir -p "$INSTALL_DIR"/{output,wordlists,logs}
chown -R "$USER:$GROUP" "$INSTALL_DIR"
echo -e "${GREEN}✓ Directories created${NC}"

# Install Python dependencies
echo -e "${YELLOW}[3/6] Installing Python dependencies...${NC}"
pip3 install -q asyncio aiohttp aiofiles redis psycopg2-binary fastapi uvicorn websockets pydantic httpx
echo -e "${GREEN}✓ Python packages installed${NC}"

# Setup PostgreSQL
echo -e "${YELLOW}[4/6] Setting up PostgreSQL...${NC}"
sudo -u postgres psql <<EOF
-- Create database and user
CREATE DATABASE scanner;
CREATE USER scanner WITH ENCRYPTED PASSWORD 'scanner';
GRANT ALL PRIVILEGES ON DATABASE scanner TO scanner;

-- Grant schema privileges
\c scanner
GRANT ALL ON SCHEMA public TO scanner;
EOF
echo -e "${GREEN}✓ PostgreSQL configured${NC}"

# Create systemd service for worker
echo -e "${YELLOW}[5/6] Creating systemd services...${NC}"

cat > /etc/systemd/system/scanner-worker.service <<'EOF'
[Unit]
Description=GF Scanner Worker
After=network.target postgresql.service redis.service
Wants=postgresql.service redis.service

[Service]
Type=simple
User=scanner
Group=scanner
WorkingDirectory=/opt/scanner
Environment="PYTHONUNBUFFERED=1"
ExecStart=/usr/bin/python3 /opt/scanner/worker.py
Restart=always
RestartSec=10
StandardOutput=append:/opt/scanner/logs/worker.log
StandardError=append:/opt/scanner/logs/worker-error.log

# Security
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true
ReadWritePaths=/opt/scanner

[Install]
WantedBy=multi-user.target
EOF

# Create systemd service for web panel
cat > /etc/systemd/system/scanner-web.service <<'EOF'
[Unit]
Description=GF Scanner Web Panel
After=network.target postgresql.service redis.service
Wants=postgresql.service redis.service

[Service]
Type=simple
User=scanner
Group=scanner
WorkingDirectory=/opt/scanner
Environment="PYTHONUNBUFFERED=1"
ExecStart=/usr/bin/python3 -m uvicorn web_panel:app --host 0.0.0.0 --port 8000
Restart=always
RestartSec=10
StandardOutput=append:/opt/scanner/logs/web.log
StandardError=append:/opt/scanner/logs/web-error.log

# Security
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true
ReadWritePaths=/opt/scanner

[Install]
WantedBy=multi-user.target
EOF

echo -e "${GREEN}✓ Systemd services created${NC}"

# Create worker script
echo -e "${YELLOW}[6/6] Creating worker script...${NC}"

cat > "$INSTALL_DIR/worker.py" <<'PYEOF'
#!/usr/bin/env python3
"""
Worker daemon - слушает Redis queue и запускает сканирования
"""

import asyncio
import json
import logging
from orchestrator import Config, Database, Scanner
import redis.asyncio as aioredis

logging.basicConfig(
    level=logging.INFO,
    format='%(asctime)s [%(levelname)s] %(message)s'
)
logger = logging.getLogger('worker')

REDIS_URL = "redis://localhost:6379/0"

async def worker():
    """Основной worker loop"""
    config = Config()
    db = Database(config)
    
    redis_client = await aioredis.from_url(REDIS_URL)
    pubsub = redis_client.pubsub()
    await pubsub.subscribe('scan_queue')
    
    logger.info("Worker started, waiting for tasks...")
    
    try:
        while True:
            message = await pubsub.get_message(ignore_subscribe_messages=True, timeout=1.0)
            
            if message and message['type'] == 'message':
                try:
                    task = json.loads(message['data'])
                    logger.info(f"Received task: {task}")
                    
                    # Обновляем конфиг из задачи
                    if task.get('ports'):
                        config.ports = task['ports']
                    if task.get('proxy_http'):
                        config.proxy_http = task['proxy_http']
                    if task.get('proxy_socks5'):
                        config.proxy_socks5 = task['proxy_socks5']
                    
                    # Запускаем сканирование
                    scanner = Scanner(config, db)
                    await scanner.scan(task['target'])
                    
                except Exception as e:
                    logger.error(f"Task failed: {e}", exc_info=True)
            
            await asyncio.sleep(0.1)
            
    except asyncio.CancelledError:
        logger.info("Worker shutting down...")
    finally:
        await pubsub.unsubscribe('scan_queue')
        await redis_client.close()

if __name__ == "__main__":
    try:
        asyncio.run(worker())
    except KeyboardInterrupt:
        logger.info("Worker stopped by user")
PYEOF

chmod +x "$INSTALL_DIR/worker.py"
chown "$USER:$GROUP" "$INSTALL_DIR/worker.py"

echo -e "${GREEN}✓ Worker script created${NC}"

# Reload systemd
systemctl daemon-reload

# Enable services
systemctl enable scanner-worker.service
systemctl enable scanner-web.service

echo -e "\n${GREEN}=== Setup Complete! ===${NC}\n"
echo -e "To start services:"
echo -e "  ${YELLOW}sudo systemctl start scanner-worker${NC}"
echo -e "  ${YELLOW}sudo systemctl start scanner-web${NC}"
echo -e ""
echo -e "To check status:"
echo -e "  ${YELLOW}sudo systemctl status scanner-worker${NC}"
echo -e "  ${YELLOW}sudo systemctl status scanner-web${NC}"
echo -e ""
echo -e "To view logs:"
echo -e "  ${YELLOW}sudo journalctl -u scanner-worker -f${NC}"
echo -e "  ${YELLOW}sudo journalctl -u scanner-web -f${NC}"
echo -e ""
echo -e "Web panel will be available at: ${GREEN}http://YOUR_SERVER_IP:8000${NC}"