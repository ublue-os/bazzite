%post --erroronfail --log=/tmp/anacoda_custom_logs/set-user-home.log
# TODO: remove this once https://github.com/rhinstaller/anaconda/releases/tag/anaconda-40.22.3.59 makes it to fedora silverblue/kinoite
set -eu

users=$(awk -F: '$3 == 1000 { print $1 }' /etc/passwd)
if [ -z "$users" ]; then
    echo "No local user with UID 1000; skipping home directory update."
else
    while IFS= read -r user; do
        usermod --home "/var/home/$user" "$user"
    done <<EOF
$users
EOF
fi
%end
