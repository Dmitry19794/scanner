#!/bin/bash
# Test all installed components

GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
NC='\033[0m'

echo -e "${YELLOW}=== Installation Verification ===${NC}\n"

ERRORS=0

# Function to test command
test_cmd() {
    local name="$1"
    local cmd="$2"
    local version_flag="${3:---version}"
    
    echo -n "Testing $name... "
    
    if command -v "$cmd" &> /dev/null; then
        echo -e "${GREEN}✓${NC}"
        $cmd $version_flag 2>&1 | head -1 | sed 's/^/  /'
        return 0
    else
        echo -e "${RED}✗ NOT FOUND${NC}"
        ((ERRORS++))
        return 1
    fi
}

# Test tools
echo -e "${YELLOW}[Tools]${NC}"
test_cmd "ZMap" "zmap" "-V"
test_cmd "httpx" "httpx" "-version"
test_cmd "Nuclei" "nuclei" "-version"
test_cmd "zgrab2" "zgrab2" "--version"
test_cmd "NetExec/CME" "netexec" "--version" || test_cmd "CrackMapExec" "crackmapexec" "--version"

echo ""
echo -e "${YELLOW}[Services]${NC}"

# Test PostgreSQL
echo -n "PostgreSQL... "
if systemctl is-active --quiet postgresql; then
    echo -e "${GREEN}✓ running${NC}"
else
    echo -e "${RED}✗ not running${NC}"
    ((ERRORS++))
fi

# Test Redis
echo -n "Redis... "
if systemctl is-active --quiet redis-server; then
    echo -e "${GREEN}✓ running${NC}"
else
    echo -e "${RED}✗ not running${NC}"
    ((ERRORS++))
fi

echo ""
echo -e "${YELLOW}[Python Packages]${NC}"

# Test Python imports
test_python_pkg() {
    local pkg="$1"
    echo -n "$pkg... "
    if python3 -c "import $pkg" 2>/dev/null; then
        echo -e "${GREEN}✓${NC}"
    else
        echo -e "${RED}✗${NC}"
        ((ERRORS++))
    fi
}

test_python_pkg "asyncio"
test_python_pkg "aiohttp"
test_python_pkg "redis"
test_python_pkg "psycopg2"
test_python_pkg "fastapi"

echo ""
echo -e "${YELLOW}[Database]${NC}"

# Test PostgreSQL connection
echo -n "PostgreSQL connection... "
if sudo -u postgres psql -c "SELECT 1" scanner &> /dev/null; then
    echo -e "${GREEN}✓${NC}"
else
    echo -e "${RED}✗${NC}"
    ((ERRORS++))
fi

# Test Redis connection
echo -n "Redis connection... "
if redis-cli ping &> /dev/null; then
    echo -e "${GREEN}✓${NC}"
else
    echo -e "${RED}✗${NC}"
    ((ERRORS++))
fi

echo ""
echo -e "${YELLOW}[Directories]${NC}"

# Test directories
test_dir() {
    local path="$1"
    echo -n "$path... "
    if [ -d "$path" ]; then
        echo -e "${GREEN}✓${NC}"
    else
        echo -e "${RED}✗${NC}"
        ((ERRORS++))
    fi
}

test_dir "/home/argentum/scanner"
test_dir "/home/argentum/scanner/output"
test_dir "/home/argentum/scanner/wordlists"
test_dir "/home/argentum/scanner/logs"

echo ""
echo -e "${YELLOW}[Files]${NC}"

# Test files
test_file() {
    local path="$1"
    echo -n "$path... "
    if [ -f "$path" ]; then
        echo -e "${GREEN}✓${NC}"
    else
        echo -e "${RED}✗ missing${NC}"
        ((ERRORS++))
    fi
}

test_file "/home/argentum/scanner/orchestrator.py"
test_file "/home/argentum/scanner/web_panel.py"
test_file "/home/argentum/scanner/worker.py"
test_file "/home/argentum/scanner/wordlists/users.txt"
test_file "/home/argentum/scanner/wordlists/passwords.txt"

echo ""
echo -e "${YELLOW}[Systemd Services]${NC}"

# Test systemd services
test_service() {
    local name="$1"
    echo -n "$name... "
    
    if systemctl is-enabled --quiet "$name" 2>/dev/null; then
        if systemctl is-active --quiet "$name"; then
            echo -e "${GREEN}✓ enabled & running${NC}"
        else
            echo -e "${YELLOW}⚠ enabled but not running${NC}"
        fi
    else
        echo -e "${RED}✗ not enabled${NC}"
    fi
}

test_service "scanner-worker"
test_service "scanner-web"

echo ""
echo -e "${YELLOW}[Nuclei Templates]${NC}"
echo -n "Templates directory... "
if [ -d "$HOME/.local/nuclei-templates" ] || [ -d "/root/.local/nuclei-templates" ]; then
    echo -e "${GREEN}✓${NC}"
    template_count=$(find /root/.local/nuclei-templates -name "*.yaml" 2>/dev/null | wc -l)
    echo "  Templates: $template_count"
else
    echo -e "${YELLOW}⚠ not found (run: nuclei -update-templates)${NC}"
fi

# Summary
echo ""
echo "================================"
if [ $ERRORS -eq 0 ]; then
    echo -e "${GREEN}✓ All checks passed!${NC}"
    echo ""
    echo "You can now:"
    echo "  1. Start services: sudo systemctl start scanner-worker scanner-web"
    echo "  2. Access web panel: http://$(hostname -I | awk '{print $1}')"
else
    echo -e "${RED}✗ $ERRORS issues found${NC}"
    echo ""
    echo "Fix issues with:"
    echo "  sudo ./quick-fix.sh"
fi
echo "================================"

exit $ERRORS
