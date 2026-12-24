#     OpenTabletDriverSetup for VOIDLINUX

# Using script
run 
```
chmod +x opentabletdriver.sh
./opentabletdriver.sh
```

# If you use template xbps of opentabletdriver-nk
run:
```
doas ln -sf /etc/sv/opentabletdriver /var/service/
sv status opentabletdriver
```
or with sudo
```
sudo ln -sf /etc/sv/opentabletdriver /var/service/
sv status opentabletdriver
```
