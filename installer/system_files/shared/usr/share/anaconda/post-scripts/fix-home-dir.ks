%post --log=/tmp/anacoda_custom_logs/fix-home-dir.log
# Anaconda before 46.6 creates users with a hardcoded /home/<name> home
# (fixed upstream in rhinstaller/anaconda 752960c9c7). On Bazzite /home is a
# symlink to /var/home and useradd defaults to HOME=/var/home, so point the
# accounts created by the installer at the real path, the same as a user added
# after install. A symlinked $HOME breaks apps that compare canonical paths,
# for example Firefox profile restore (ublue-os/bazzite#6562).
base=$(sed -n 's/^HOME=//p' /etc/default/useradd)
case "$base" in
    /var/home) ;;
    *) exit 0 ;;
esac

awk -F: '$3 >= 1000 && $3 < 60000 && $6 ~ "^/home/" { print $1 ":" $6 }' /etc/passwd |
while IFS=: read -r name home; do
    usermod -d "${base}/${home#/home/}" "$name" && echo "Moved home of ${name}: ${home} -> ${base}/${home#/home/}"
done
%end
