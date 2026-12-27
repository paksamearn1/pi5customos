#!/bin/bash
# Builds a tiny Pi 5 M3U player image. Run on Linux or WSL2, NOT as root.
# Needs about 20 GB free disk and internet.
set -e
export PATH=$(echo "$PATH" | tr ':' '\n' | grep -v ' ' | paste -sd:)  # WSL paths with spaces break Buildroot
D="$HOME/pitv"; mkdir -p "$D/overlay/etc/init.d" "$D/overlay/etc/mpv" "$D/overlay/boot"
cd "$D"
[ -d buildroot ] || git clone --depth 1 https://github.com/buildroot/buildroot.git

cat > overlay/etc/mpv/mpv.conf <<'X'
hwdec=auto-safe
profile=fast
cache=yes
demuxer-max-bytes=64MiB
idle=yes
force-window=yes
loop-playlist=inf
X

cat > overlay/etc/mpv/input.conf <<'X'
UP playlist-prev
DOWN playlist-next
LEFT add volume -5
RIGHT add volume 5
ENTER script-binding select/select-playlist
MENU script-binding select/select-playlist
MBTN_LEFT script-binding select/select-playlist
MBTN_RIGHT script-binding select/select-playlist
WHEEL_UP playlist-prev
WHEEL_DOWN playlist-next
VOLUME_UP add volume 5
VOLUME_DOWN add volume -5
MUTE cycle mute
PLAYPAUSE cycle pause
X

cat > overlay/etc/init.d/S99tv <<'X'
#!/bin/sh
[ "$1" = start ] || exit 0
(
  mount -o ro /dev/mmcblk0p1 /boot
  get() { grep -m1 "^$1=" /boot/tv.txt | cut -d= -f2- | tr -d '\r'; }
  SSID=$(get ssid); PASS=$(get password); COUNTRY=$(get country); URL=$(get url)
  printf 'country=%s\nnetwork={\n ssid="%s"\n psk="%s"\n}\n' "$COUNTRY" "$SSID" "$PASS" > /tmp/wpa.conf
  until ip link show wlan0 >/dev/null 2>&1; do sleep 0.5; done
  wpa_supplicant -B -i wlan0 -c /tmp/wpa.conf
  udhcpc -b -i wlan0
  until ip route | grep -q default; do sleep 1; done
  ntpd -q -n -p pool.ntp.org   # correct clock for HTTPS
  export XDG_RUNTIME_DIR=/tmp/run; mkdir -p -m 700 $XDG_RUNTIME_DIR
  while true; do
    seatd-launch -- cage -s -- mpv --config-dir=/etc/mpv "$URL"
    sleep 2
  done
) >/tmp/tv.log 2>&1 &
X

printf 'ssid=YOUR_WIFI\npassword=YOUR_PASSWORD\ncountry=PK\nurl=http://example.com/list.m3u\n' > tv.txt

cat > post.sh <<X
#!/bin/sh
chmod +x "\$TARGET_DIR/etc/init.d/S99tv"
cp "$D/tv.txt" "\$BINARIES_DIR/rpi-firmware/tv.txt"
X
chmod +x post.sh

cd buildroot
make raspberrypi5_defconfig
cat >> .config <<X
BR2_ROOTFS_DEVICE_CREATION_DYNAMIC_EUDEV=y
BR2_SYSTEM_DHCP=""
BR2_ROOTFS_OVERLAY="$D/overlay"
BR2_ROOTFS_POST_BUILD_SCRIPT="board/raspberrypi5/post-build.sh $D/post.sh"
BR2_TARGET_ROOTFS_EXT2_SIZE="300M"
BR2_PACKAGE_MESA3D=y
BR2_PACKAGE_MESA3D_GALLIUM_DRIVER_V3D=y
BR2_PACKAGE_MESA3D_GALLIUM_DRIVER_VC4=y
BR2_PACKAGE_MESA3D_GBM=y
BR2_PACKAGE_MESA3D_OPENGL_EGL=y
BR2_PACKAGE_MESA3D_OPENGL_ES=y
BR2_PACKAGE_SEATD=y
BR2_PACKAGE_SEATD_DAEMON=y
BR2_PACKAGE_WAYLAND=y
BR2_PACKAGE_CAGE=y
BR2_PACKAGE_MPV=y
BR2_PACKAGE_LUAJIT=y
BR2_PACKAGE_ALSA_LIB=y
BR2_PACKAGE_OPENSSL=y
BR2_PACKAGE_LIBOPENSSL=y
BR2_PACKAGE_CA_CERTIFICATES=y
BR2_PACKAGE_FONTCONFIG=y
BR2_PACKAGE_DEJAVU=y
BR2_PACKAGE_WPA_SUPPLICANT=y
BR2_PACKAGE_WPA_SUPPLICANT_NL80211=y
BR2_PACKAGE_WPA_SUPPLICANT_WPA3=y
BR2_PACKAGE_BRCMFMAC_SDIO_FIRMWARE_RPI=y
BR2_PACKAGE_BRCMFMAC_SDIO_FIRMWARE_RPI_WIFI=y
X
make olddefconfig
[ "$1" = config-only ] && exit 0
make
echo "Image: $D/buildroot/output/images/sdcard.img"
