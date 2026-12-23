#!/bin/sh
# Gives ssh the password of the Mac Workdeck signs in to (other Macs spec §5). ssh starts this with its question. Only that
# Mac's own is answered: no key's passphrase, no yes or no, and no other Mac on the way there.
login=${WORKDECK_LOGIN:?}
case $1 in
"$login's password:"* | "($login) "*) ;;
*) exit 1 ;;
esac
# Without the spaces at its end, which not every Mac sends.
question=${1%"${1##*[![:space:]]}"}
case $question in
*assword:) exec /bin/cat "${WORKDECK_PASSWORD_PIPE:?}" ;;
esac
exit 1
