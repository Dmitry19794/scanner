#!/bin/bash
# Исправление установки для виртуального окружения

set -e

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

SCANNER_DIR="/home/argentum/scanner"
VENV_DIR="$SCANNER_DIR/venv"

echo -e "${GREEN}=== Fixing Virtual Environment ===${NC}\n"

# Переход в директорию
cd "$SCANNER_DIR"

# Проверка существования venv
if [ ! -d "$VENV_DIR" ]; then
    echo -e "${YELLOW}Creating virtual environment...${NC}"
    python3 -m venv "$VENV_DIR"
else
    echo -e "${GREEN}✓ Virtual environment exists${NC}"
fi

# Активация venv
echo -e "${YELLOW}Activating virtual environment...${NC}"
source "$VENV_DIR/bin/activate"

# Обновление pip
echo -e "${YELLOW}Updating pip...${NC}"
pip install --upgrade pip

# Установка всех необходимых пакетов
echo -e "${YELLOW}Installing Python packages...${NC}"

pip install \
    asyncio \
    aiohttp \
    aiofiles \
    redis \
    psycopg2-binary \
    fastapi \
    uvicorn \
    websockets \
    pydantic \
    httpx \
    python-multipart

echo -e "\n${GREEN}✓ All packages installed${NC}\n"

# Проверка импортов
echo -e "${YELLOW}Verifying packages...${NC}"

python3 << 'PYEOF'
import sys

packages = [
    'asyncio',
    'aiohttp',
    'aiofiles', 
    'redis',
    'psycopg2',
    'fastapi',
    'uvicorn',
    'websockets',
    'pydantic',
    'httpx'
]

failed = []
for pkg in packages:
    try:
        __import__(pkg)
        print(f"✓ {pkg}")
    except ImportError as e:
        print(f"✗ {pkg}: {e}")
        failed.append(pkg)

if failed:
    print(f"\nFailed to import: {', '.join(failed)}")
    sys.exit(1)
else:
    print("\n✓ All packages imported successfully!")
PYEOF

# Обновление systemd сервисов для использования venv
echo -e "\n${YELLOW}Updating systemd services...${NC}"

# Scanner Worker Service
sudo tee /etc/systemd/system/scanner-worker.service > /dev/null <<EOF
[Unit]
Description=GF Scanner Worker
After=network.target postgresql.service redis.service

[Service]
Type=simple
User=argentum
WorkingDirectory=$SCANNER_DIR
Environment="PATH=$VENV_DIR/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
Environment="PYTHONUNBUFFERED=1"
ExecStart=$VENV_DIR/bin/python $SCANNER_DIR/worker.py
Restart=always
RestartSec=10
StandardOutput=append:$SCANNER_DIR/logs/worker.log
StandardError=append:$SCANNER_DIR/logs/worker-error.log

[Install]
WantedBy=multi-user.target
EOF

# Scanner Web Service  
sudo tee /etc/systemd/system/scanner-web.service > /dev/null <<EOF
[Unit]
Description=GF Scanner Web Panel
After=network.target

[Service]
Type=simple
User=argentum
WorkingDirectory=$SCANNER_DIR
Environment="PATH=$VENV_DIR/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
Environment="PYTHONUNBUFFERED=1"
ExecStart=$VENV_DIR/bin/uvicorn web_panel:app --host 0.0.0.0 --port 8000
Restart=always
RestartSec=10
StandardOutput=append:$SCANNER_DIR/logs/web.log
StandardError=append:$SCANNER_DIR/logs/web-error.log

[Install]
WantedBy=multi-user.target
EOF

echo -e "${GREEN}✓ Systemd services updated${NC}"

# Reload systemd
sudo systemctl daemon-reload

# Обновление Nuclei templates
echo -e "\n${YELLOW}Updating Nuclei templates...${NC}"
nuclei -update-templates -silent || echo "Templates update attempted"

echo -e "\n${GREEN}╔══════════════════════════════════════════╗${NC}"
echo -e "${GREEN}║   Virtual Environment Fixed!             ║${NC}"
echo -e "${GREEN}╚══════════════════════════════════════════╝${NC}\n"

echo -e "${YELLOW}Next steps:${NC}"
echo "1. Restart services:"
echo "   ${GREEN}sudo systemctl restart scanner-worker${NC}"
echo "   ${GREEN}sudo systemctl restart scanner-web${NC}"
echo ""
echo "2. Check status:"
echo "   ${GREEN}sudo systemctl status scanner-worker${NC}"
echo "   ${GREEN}sudo systemctl status scanner-web${NC}"
echo ""
echo "3. View logs:"
echo "   ${GREEN}sudo journalctl -u scanner-web -f${NC}"
echo "   ${GREEN}tail -f $SCANNER_DIR/logs/web.log${NC}"
echo ""
echo "4. Test web panel:"
echo "   ${GREEN}curl http://localhost:8000${NC}"