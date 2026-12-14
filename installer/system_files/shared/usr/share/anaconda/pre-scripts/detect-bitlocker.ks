%pre --erroronfail --log=/tmp/anacoda_custom_logs/detect_bitlocker.log
DOCS_QR=/tmp/detect_bitlocker_qr.png
IS_BITLOCKER=$(lsblk -o FSTYPE --json | jq '.blockdevices | map(select(.fstype == "BitLocker")) | . != []')
{ WARNING_MSG="$(</dev/stdin)"; } << 'WARNINGEOF'
<span size="x-large">Windows Bitlocker partition detected</span>

It might interrupt the installation process.
In such case, please, do <b>one</b> of the following:
    a) Disconnect its storage drive.
    b) Disable Bitlocker in Windows.

Do not delete the Bitlocker partition unless you intend to erase its data.

Do you wish to continue?
WARNINGEOF

if [[ $IS_BITLOCKER =~ true ]]; then
    qrencode -o $DOCS_QR "https://www.wikihow.com/Turn-Off-BitLocker"
    _RETCODE=0
    if run0 --user=liveuser yad \
        --on-top \
        --timeout=10 \
        --image=$DOCS_QR \
        --text="$WARNING_MSG" \
        --button="Yes, I'm aware, continue":0 --button="Cancel installation":10; then
        _RETCODE=0
    else
        _RETCODE=$?
    fi
    case $_RETCODE in
        10) pkill liveinst; pkill firefox; exit 0 ;;
        0) ;;
        *) echo "BitLocker warning dialog failed with exit code $_RETCODE; continuing installation." >&2 ;;
    esac
fi
%end
