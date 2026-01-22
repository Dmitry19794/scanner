#!/bin/bash
# Полное исправление прав доступа и настройка окружения

set -e

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
BLUE='\033[0;34m'
NC='\033[0m'

SCANNER_DIR="/home/argentum/scanner"
USER="argentum"

echo -e "${BLUE}"
cat << "EOF"
╔══════════════════════════════════════════════════════════════╗
║                                                              ║
║              Complete Permissions Fix                        ║
║                                                              ║
╚══════════════════════════════════════════════════════════════╝
EOF
echo -e "${NC}\n"

if [ "$EUID" -ne 0 ]; then 
    echo -e "${RED}Please run as root: sudo $0${NC}"
    exit 1
fi

# 1. Исправление владельца файлов
echo -e "${YELLOW}[1/6] Fixing file ownership...${NC}"
chown -R "$USER:$USER" "$SCANNER_DIR"
find "$SCANNER_DIR" -type d -exec chmod 755 {} \;
find "$SCANNER_DIR" -name "*.py" -exec chmod 644 {} \;
find "$SCANNER_DIR" -name "*.sh" -exec chmod 755 {} \;
echo -e "${GREEN}✓ Ownership fixed${NC}"

# 2. Настройка групп
echo -e "\n${YELLOW}[2/6] Adding user to groups...${NC}"
usermod -aG systemd-journal "$USER" 2>/dev/null || true
usermod -aG redis "$USER" 2>/dev/null || true
echo -e "${GREEN}✓ Groups configured${NC}"

# 3. Passwordless sudo для systemctl
echo -e "\n${YELLOW}[3/6] Configuring passwordless sudo...${NC}"
cat > /etc/sudoers.d/scanner <<EOF
# Scanner service management
$USER ALL=(ALL) NOPASSWD: /bin/systemctl start scanner-*
$USER ALL=(ALL) NOPASSWD: /bin/systemctl stop scanner-*
$USER ALL=(ALL) NOPASSWD: /bin/systemctl restart scanner-*
$USER ALL=(ALL) NOPASSWD: /bin/systemctl status scanner-*
$USER ALL=(ALL) NOPASSWD: /bin/systemctl daemon-reload
$USER ALL=(ALL) NOPASSWD: /bin/journalctl
$USER ALL=(ALL) NOPASSWD: /usr/sbin/zmap
EOF
chmod 440 /etc/sudoers.d/scanner
echo -e "${GREEN}✓ Passwordless sudo configured${NC}"

# 4. PostgreSQL authentication
echo -e "\n${YELLOW}[4/6] Configuring PostgreSQL...${NC}"
PGPASS_FILE="/home/$USER/.pgpass"
echo "localhost:5432:scanner:scanner:scanner" > "$PGPASS_FILE"
chown "$USER:$USER" "$PGPASS_FILE"
chmod 600 "$PGPASS_FILE"
echo -e "${GREEN}✓ PostgreSQL auth configured${NC}"

# 5. Создание удобных алиасов
echo -e "\n${YELLOW}[5/6] Setting up aliases...${NC}"

BASHRC="/home/$USER/.bashrc"

# Удаляем старые алиасы если есть
sed -i '/# ===== Scanner Aliases =====/,/^$/d' "$BASHRC" 2>/dev/null || true

# Добавляем новые
cat >> "$BASHRC" <<'ALIASES'

# ===== Scanner Aliases =====
alias scd='cd /home/argentum/scanner'
alias sact='cd /home/argentum/scanner && source venv/bin/activate'
alias sstart='sudo systemctl start scanner-worker scanner-web'
alias sstop='sudo systemctl stop scanner-worker scanner-web'
alias srestart='sudo systemctl restart scanner-worker scanner-web'
alias sstatus='systemctl status scanner-worker scanner-web --no-pager'
alias slogs='sudo journalctl -u scanner-worker -u scanner-web -f'
alias stest='cd /home/argentum/scanner && ./test-worker.sh'

# Quick status check
scheck() {
    echo "Worker: $(systemctl is-active scanner-worker)"
    echo "Web:    $(systemctl is-active scanner-web)"
    echo "Panel:  http://$(hostname -I | awk '{print $1}'):8000"
}

# Edit scanner files
sedit() {
    nano "/home/argentum/scanner/$1"
}

ALIASES

chown "$USER:$USER" "$BASHRC"
echo -e "${GREEN}✓ Aliases configured${NC}"

# 6. Создание скрипта управления
echo -e "\n${YELLOW}[6/6] Creating management script...${NC}"

mkdir -p /home/$USER/bin

cat > /home/$USER/bin/sc <<'SCRIPT'
#!/bin/bash
# Scanner quick control

case "$1" in
    start|up)
        sudo systemctl start scanner-worker scanner-web
        echo "✓ Scanner started"
        ;;
    stop|down)
        sudo systemctl stop scanner-worker scanner-web
        echo "✓ Scanner stopped"
        ;;
    restart|reload)
        sudo systemctl restart scanner-worker scanner-web
        echo "✓ Scanner restarted"
        ;;
    status|st)
        systemctl status scanner-worker scanner-web --no-pager
        ;;
    logs|log)
        sudo journalctl -u scanner-worker -u scanner-web -f
        ;;
    test)
        cd /home/argentum/scanner && ./test-worker.sh
        ;;
    check)
        echo "Worker: $(systemctl is-active scanner-worker)"
        echo "Web:    $(systemctl is-active scanner-web)"
        echo "Panel:  http://$(hostname -I | awk '{print $1}'):8000"
        ;;
    edit)
        cd /home/argentum/scanner
        nano "$2"
        ;;
    *)
        echo "Scanner Control - Quick commands"
        echo ""
        echo "Usage: sc <command>"
        echo ""
        echo "Commands:"
        echo "  start, up       - Start services"
        echo "  stop, down      - Stop services"
        echo "  restart, reload - Restart services"
        echo "  status, st      - Show status"
        echo "  logs, log       - Follow logs"
        echo "  test            - Run diagnostics"
        echo "  check           - Quick status"
        echo "  edit <file>     - Edit file"
        exit 1
        ;;
esac
SCRIPT

chmod +x /home/$USER/bin/sc
chown "$USER:$USER" /home/$USER/bin/sc

# Добавить ~/bin в PATH
if ! grep -q 'export PATH="$HOME/bin:$PATH"' "$BASHRC"; then
    echo 'export PATH="$HOME/bin:$PATH"' >> "$BASHRC"
fi

echo -e "${GREEN}✓ Management script created${NC}"

echo -e "\n${GREEN}╔══════════════════════════════════════════╗${NC}"
echo -e "${GREEN}║   Setup Complete!                        ║${NC}"
echo -e "${GREEN}╚══════════════════════════════════════════╝${NC}\n"

echo -e "${YELLOW}New commands available (after re-login):${NC}\n"

echo -e "${GREEN}Super quick (using 'sc' command):${NC}"
echo "  sc start           - Start scanner"
echo "  sc stop            - Stop scanner"
echo "  sc restart         - Restart scanner"
echo "  sc status          - Show status"
echo "  sc logs            - Follow logs"
echo "  sc test            - Run tests"
echo "  sc check           - Quick check"
echo "  sc edit worker.py  - Edit file"
echo ""
echo -e "${GREEN}Aliases:${NC}"
echo "  scd                - cd /home/argentum/scanner"
echo "  sact               - Activate venv"
echo "  sstart             - Start services"
echo "  sstop              - Stop services"
echo "  srestart           - Restart services"
echo "  sstatus            - Show status"
echo "  slogs              - Follow logs"
echo "  stest              - Run tests"
echo "  scheck             - Quick check"
echo "  sedit <file>       - Edit file"
echo ""
echo -e "${YELLOW}To activate now (without re-login):${NC}"
echo "  source ~/.bashrc"
echo ""
echo -e "${YELLOW}No more sudo needed for:${NC}"
echo "  ✓ systemctl commands (scanner services)"
echo "  ✓ journalctl (logs)"
echo "  ✓ zmap (scanning)"
echo ""
echo -e "${GREEN}Try now:${NC}"
echo "  source ~/.bashrc && sc check"