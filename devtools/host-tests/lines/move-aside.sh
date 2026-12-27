d=$(sudo mktemp -d /root/claude-box-aside.XXXXXX) && sudo mv -- /etc/claude-box/plugins/ncs3-4.plugin "$d/" && echo "moved to: $d"
