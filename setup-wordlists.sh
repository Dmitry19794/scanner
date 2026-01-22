#!/bin/bash
# Setup wordlists for brute-force attacks

WORDLIST_DIR="/home/argentum/scanner/wordlists"

echo "Creating wordlists..."

# Common usernames
cat > "$WORDLIST_DIR/users.txt" <<'EOF'
root
admin
administrator
user
test
guest
mysql
postgres
oracle
tomcat
nginx
apache
jenkins
ubuntu
centos
debian
pi
vagrant
git
ftp
support
info
webmaster
postmaster
backup
operator
public
monitor
grafana
elastic
kibana
splunk
zabbix
nagios
EOF

# Common passwords (top 100)
cat > "$WORDLIST_DIR/passwords.txt" <<'EOF'
123456
password
12345678
qwerty
123456789
12345
1234
111111
1234567
dragon
123123
baseball
iloveyou
trustno1
1234567890
sunshine
master
welcome
shadow
ashley
football
jesus
michael
ninja
mustang
password1
admin
admin123
root
toor
pass
test
guest
oracle
mysql
postgres
ubuntu
centos
debian
changeme
password123
letmein
monkey
login
starwars
internet
Password1
Password123
Admin123
Root123
P@ssw0rd
P@ssword
P@ssword1
Admin@123
default
qwerty123
abc123
welcome123
passw0rd
secret
password1!
password!
admin1
admin2
administrator123
support
EOF

# Top ports passwords
cat > "$WORDLIST_DIR/ssh_passwords.txt" <<'EOF'
toor
root123
password
123456
admin
P@ssw0rd
changeme
raspberry
ubuntu
alpine
EOF

# MySQL specific
cat > "$WORDLIST_DIR/mysql_passwords.txt" <<'EOF'
root
mysql
password
123456
admin
P@ssw0rd
changeme
EOF

# PostgreSQL specific  
cat > "$WORDLIST_DIR/postgres_passwords.txt" <<'EOF'
postgres
password
123456
admin
P@ssw0rd
changeme
EOF

echo "✓ Wordlists created in $WORDLIST_DIR"
echo ""
echo "Files created:"
ls -lh "$WORDLIST_DIR"