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
tls-verify=no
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

mkdir -p overlay/etc/mpv/scripts
cat > overlay/etc/mpv/scripts/tv.lua <<'X'
local SAVE = os.getenv("TV_STATE") or "/var/lib/tv-last"
local restored, typed, timer = false, "", nil

mp.add_hook("on_load", 50, function()
  local n = mp.get_property_number("playlist-count", 0)
  if n < 2 then return end   -- M3U not expanded yet
  if not restored then
    restored = true
    local f = io.open(SAVE)
    if f then
      local last = f:read("*l"); f:close()
      for i = 0, n - 1 do
        if mp.get_property("playlist/" .. i .. "/filename") == last then
          if i ~= mp.get_property_number("playlist-pos") then
            mp.set_property_number("playlist-pos", i)
            return
          end
          break
        end
      end
    end
  end
  local f = io.open(SAVE, "w")
  if f then f:write(mp.get_property("path"), "\n"); f:close() end
end)

local function go()
  local c = tonumber(typed); typed = ""
  if c and c >= 1 and c <= mp.get_property_number("playlist-count", 0) then
    mp.set_property_number("playlist-pos", c - 1)
  else
    mp.osd_message("No channel " .. tostring(c))
  end
end

for d = 0, 9 do
  for _, key in ipairs({tostring(d), "KP" .. d}) do
    mp.add_forced_key_binding(key, "num-" .. key, function()
      typed = (typed .. d):sub(-5)
      mp.osd_message("Channel " .. typed, 2)
      if timer then timer:kill() end
      timer = mp.add_timeout(1.5, go)
    end)
  end
end
X

cat > overlay/etc/init.d/S99tv <<'X'
#!/bin/sh
[ "$1" = start ] || exit 0
(
  ROOT=$(sed 's/.*root=\([^ ]*\).*/\1/' /proc/cmdline)
  case $ROOT in /dev/mmcblk*) BOOTDEV=${ROOT%p2}p1 ;; *) BOOTDEV=${ROOT%2}1 ;; esac
  mount -o ro $BOOTDEV /boot
  get() { grep -m1 "^$1=" /boot/tv.txt | cut -d= -f2- | tr -d '\r'; }
  SSID=$(get ssid); PASS=$(get password); COUNTRY=$(get country); URL=$(get url)
  printf 'country=%s\nnetwork={\n ssid="%s"\n psk="%s"\n}\n' "$COUNTRY" "$SSID" "$PASS" > /tmp/wpa.conf
  until ip link show wlan0 >/dev/null 2>&1; do sleep 0.5; done
  wpa_supplicant -B -i wlan0 -c /tmp/wpa.conf
  until udhcpc -i wlan0 -n -t 5 -T 2; do sleep 2; done
  until ip route | grep -q default; do sleep 1; done
  # no clock sync: busybox here has no ntpd
  export XDG_RUNTIME_DIR=/tmp/run; mkdir -p -m 700 $XDG_RUNTIME_DIR
  CARD=vc4hdmi0
  grep -qx connected /sys/class/drm/card*-HDMI-A-2/status && CARD=vc4hdmi1
  sed -i '/^ao=/d; /^audio-device=/d' /etc/mpv/mpv.conf
  printf 'ao=alsa\naudio-device=alsa/hdmi:CARD=%s,DEV=0\n' $CARD >> /etc/mpv/mpv.conf
  while true; do
    cage -s -- mpv --config-dir=/etc/mpv "$URL"
    sleep 2
  done
) >/tmp/tv.log 2>&1 &
# save the player log to the drive after 90 s, no typing needed
( sleep 90; mount -o remount,rw /boot; head -c 200000 /tmp/tv.log > /boot/log.txt; sync; mount -o remount,ro /boot ) &
X

printf 'ssid=YOUR_WIFI\npassword=YOUR_PASSWORD\ncountry=PK\nurl=http://example.com/list.m3u\n' > tv.txt

# overlay needed by newer (D0 chip) Pi 5 boards
for f in bcm2712d0.dtbo overlay_map.dtb vc4-kms-v3d-pi5.dtbo; do
  wget -q -O "$f" "https://raw.githubusercontent.com/raspberrypi/firmware/master/boot/overlays/$f"
done

cat > post.sh <<X
#!/bin/sh
chmod +x "\$TARGET_DIR/etc/init.d/S99tv"
cp "$D/tv.txt" "\$BINARIES_DIR/rpi-firmware/tv.txt"
mkdir -p "\$BINARIES_DIR/rpi-firmware/overlays"
cp "$D/bcm2712d0.dtbo" "$D/overlay_map.dtb" "$D/vc4-kms-v3d-pi5.dtbo" "\$BINARIES_DIR/rpi-firmware/overlays/"
echo "dtoverlay=vc4-kms-v3d-pi5" >> "\$BINARIES_DIR/rpi-firmware/config.txt"
sed -i 's#root=/dev/mmcblk0p2#root=/dev/sda2#; 1 s/$/ net.ifnames=0 loglevel=3/' "\$BINARIES_DIR/rpi-firmware/cmdline.txt"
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
BR2_PACKAGE_XKEYBOARD_CONFIG=y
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
