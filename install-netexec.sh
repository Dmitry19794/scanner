#!/bin/bash
# Install NetExec (modern CrackMapExec fork)

set -e

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

echo -e "${GREEN}=== NetExec Installation (CrackMapExec Fork) ===${NC}\n"

if [ "$EUID" -ne 0 ]; then 
    echo -e "${RED}Please run as root: sudo $0${NC}"
    exit 1
fi

# Check if already installed
if command -v netexec &> /dev/null || command -v nxc &> /dev/null; then
    echo -e "${GREEN}✓ NetExec already installed!${NC}"
    netexec --version 2>/dev/null || nxc --version
    exit 0
fi

echo -e "${YELLOW}NetExec is the maintained fork of CrackMapExec${NC}"
echo -e "${YELLOW}Installing via pipx (isolated environment)...${NC}\n"

# Ensure pipx is installed
apt install -y pipx python3-dev python3-pip libffi-dev libssl-dev

# Setup pipx environment
export PIPX_HOME=/home/argentum/pipx
export PIPX_BIN_DIR=/usr/local/bin

# Add to PATH permanently
if ! grep -q "PIPX_BIN_DIR" /etc/profile; then
    echo 'export PIPX_BIN_DIR=/usr/local/bin' >> /etc/profile
    echo 'export PATH=$PATH:$PIPX_BIN_DIR' >> /etc/profile
fi

# Ensure pipx is bootstrapped
pipx ensurepath

echo -e "${YELLOW}Installing NetExec...${NC}"

# Install NetExec via pipx (recommended method)
if pipx install git+https://github.com/Pennyw0rth/NetExec.git; then
    echo -e "${GREEN}✓ NetExec installed successfully!${NC}"
else
    echo -e "${YELLOW}Trying alternative installation method...${NC}"
    
    # Alternative: Install from PyPI
    pipx install netexec || {
        echo -e "${RED}pipx installation failed, trying apt method...${NC}"
        
        # For Kali/Debian-based with apt
        apt update
        apt install -y netexec 2>/dev/null || {
            echo -e "${RED}apt installation failed${NC}"
            exit 1
        }
    }
fi

# Verify installation
if command -v netexec &> /dev/null; then
    echo -e "\n${GREEN}✓ NetExec installed successfully!${NC}"
    netexec --version
    
    # Create crackmapexec alias for compatibility
    ln -sf "$(which netexec)" /usr/local/bin/crackmapexec 2>/dev/null || true
    ln -sf "$(which netexec)" /usr/local/bin/cme 2>/dev/null || true
    
    echo -e "\n${GREEN}Aliases created:${NC}"
    echo "  crackmapexec -> netexec"
    echo "  cme -> netexec"
    
elif command -v nxc &> /dev/null; then
    echo -e "\n${GREEN}✓ NetExec (nxc) installed successfully!${NC}"
    nxc --version
    
    # Create aliases
    ln -sf "$(which nxc)" /usr/local/bin/netexec 2>/dev/null || true
    ln -sf "$(which nxc)" /usr/local/bin/crackmapexec 2>/dev/null || true
    ln -sf "$(which nxc)" /usr/local/bin/cme 2>/dev/null || true
    
else
    echo -e "${RED}✗ Installation failed${NC}"
    exit 1
fi

# Initialize NetExec database
echo -e "\n${YELLOW}Initializing NetExec database...${NC}"
netexec smb --help > /dev/null 2>&1 || true

echo -e "\n${GREEN}╔══════════════════════════════════════════╗${NC}"
echo -e "${GREEN}║   NetExec Installation Complete!        ║${NC}"
echo -e "${GREEN}╚══════════════════════════════════════════╝${NC}\n"

echo -e "${YELLOW}Usage:${NC}"
echo "  netexec smb 192.168.1.0/24 -u admin -p passwords.txt"
echo "  netexec ssh 10.10.10.10 -u root -p rockyou.txt"
echo "  netexec winrm target.com -u administrator -H <hash>"
echo ""
echo -e "${YELLOW}Or use legacy commands:${NC}"
echo "  crackmapexec smb ..."
echo "  cme smb ..."
