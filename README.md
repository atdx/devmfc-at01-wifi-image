# devmfc AT01 WiFi + IR + Bluetooth image builder

Workflow GitHub Actions untuk membuat image **devmfc Debian Trixie minimal** yang sudah
mendukung **WiFi Unisoc UWE5621**, **IR remote**, **Bluetooth Unisoc UWE5621**, **audio
Bluetooth A2DP / USB**, **zram swap**, **regulatory domain Indonesia**, dan **cleanup
image** di **Advan AT01 / Akari AX810**.

Image diambil dari rilis resmi [devmfc/debian-on-amlogic](https://github.com/devmfc/debian-on-amlogic)
lalu di-remaster di runner GitHub Actions: partisi rootfs ext4 diinjeksi firmware/driver/unit,
partisi boot FAT diberi DTB kustom IR + konfigurasi box AT01.

## Fitur yang ditambahkan

### WiFi (Unisoc UWE5621)

- Driver: `uwe5621_bsp_sdio.ko` + `sprdwl_ng.ko` (prebuilt, vermagic cocok dengan kernel image)
- Firmware: `/lib/firmware/unisoc/wcnmodem.bin`
- Kalibrasi RF: `/vendor/etc/wifi_56630001_3ant.ini`
- Autoload modul saat boot: `/etc/modules-load.d/wifi-uwe5621.conf`
- **Tanpa auto-connect WiFi**: tidak ada kredensial, profil, atau script koneksi otomatis
  di dalam image. WiFi Anda konek manual setelah boot.
- `wpa_supplicant@wlan0.service` diberi drop-in `ConditionPathExists` pada
  `/etc/wpa_supplicant/wpa_supplicant-wlan0.conf`, jadi saat belum ada profil WiFi unit
  ini di-skip (systemd tetap `running`, bukan `degraded`).

### Bluetooth (Unisoc UWE5621, `sprdbt_tty`)

- Driver: `sprdbt_tty.ko` (prebuilt, dependensi `uwe5621_bsp_sdio` + `rfkill`) dengan
  vendor init PSKEY/RF di dalam kernel (`vendor_init=Y`, default), jadi tidak butuh
  `hciattach_opi` dari vendor.
- Firmware:
  - `/lib/firmware/unisoc/bt_configure_pskey.ini` — `feature_set` byte ke-2 diubah dari
    `0xFF` menjadi `0xFE` untuk mematikan klaim **Park mode** (`lmp_park_capable`) yang
    ditolak controller AT01 (`hciconfig hci0 up` gagal dengan
    `Opcode 0x080f failed: -22` / Write Default Link Policy Settings). Perbaikan ini sama
    dengan patch Armbian untuk AW859A.
  - `/lib/firmware/unisoc/bt_configure_rf.ini` — parameter RF asli vendor.
- Autoload: `/etc/modules-load.d/bt-sprdbt.conf` (`sprdbt_tty`).
- Unit systemd: `/etc/systemd/system/btattach-at01.service` (enabled di
  `multi-user.target.wants`), menjalankan `modprobe sprdbt_tty`,
  `rfkill unblock bluetooth`, lalu `btattach -B /dev/ttyBT0 -P h4`.
- BlueZ (`bluetoothd`, `bluetoothctl`, `btattach`, `rfkill`) sudah tersedia di image
  resmi devmfc. Begitu `hci0` muncul, `bluetooth.target` aktif dan `bluetooth.service`
  menyalakan controller.
- Tidak mengganggu WiFi: driver BT hanya menambah subsistem `MARLIN_BLUETOOTH` pada chip
  yang sama, sedangkan Wi-Fi tetap dipegang `sprdwl_ng`.

### IR remote (Amlogic SC2 `meson-ir`)

- DTB kustom: `/boot/dtb-<krel>/amlogic/meson-sc2-ah212-generic-at01-ir.dtb`
  (node `ir@84040` + pinctrl `remote_input_d5`, protokol NEC hardware decoder).
- Konfigurasi boot:
  - `/boot/box-config/box-at01.config` (menunjuk DTB IR di atas)
  - `/boot/boot.config` diubah dari `box=s905x4_generic` menjadi `box=at01`
- Paket `ir-keytable` (dari paket Debian Trixie `1.30.1-1`) diekstrak ke rootfs:
  `/usr/bin/ir-keytable`, rule udev `/usr/lib/udev/rules.d/70-infrared.rules`,
  `/etc/rc_maps.cfg`.
- Keymap: `/etc/rc_keymaps/at01-remote.toml` (128 mapping, remote **B043** asli dan
  **LM-B02**), dimuat otomatis oleh udev lewat entri `*  rc-empty  at01-remote.toml` di
  `/etc/rc_maps.cfg`.
- Backup file boot asli ditaruh di partisi boot: `boot.config.bak-at01` dan
  `box-config/box-s905x4_generic.config.bak-at01`.

### zram swap

- `/etc/ztab` hanya mengaktifkan swap zram (`lzo-rle`, mem_limit 250M, disk_size 750M,
  prioritas 10, swappiness 150). Entri `log` (overlay `/var/log`) dinonaktifkan karena
  menghentikan journald sementara dan tidak diperlukan.
- `/etc/tmpfiles.d/zram-config-log.conf` membuat `/usr/local/share/zram-config/log`
  agar `zram-config.service` tidak gagal menulis log.
- Override qubian `if_rootfs_on_sdcard` dipertahankan; rootfs box memang di SD card.
- Verifikasi: `systemctl status zram-config`, `swapon --show`, `zramctl`.

### Regulatory domain WiFi

- `/etc/modprobe.d/cfg80211.conf`: `options cfg80211 ieee80211_regdom=ID`.
- `/etc/alternatives/regulatory.db` dan `.p7s` diarahkan ke database **upstream**
  (`wireless-regdb` versi Debian ditandatangani key yang tidak dikenali kernel devmfc:
  `cfg80211: loaded regulatory.db is malformed or signature is missing/invalid`).
- Verifikasi: `iw reg get` -> `country ID`; `dmesg | grep -i regulatory`.
- Tidak mengubah `wpa_supplicant`/`wlan0`; koneksi WiFi yang sedang jalan tidak diputus.

### Timeout `systemd-networkd-wait-online`

- Drop-in `/etc/systemd/system/systemd-networkd-wait-online.service.d/10-at01.conf`
  mengganti override qubian (`--any --timeout=20`) menjadi `--any --timeout=5`.
- Drop-in `/etc/systemd/network/20-wlan0.network.d/10-required-for-online.conf`:
  `RequiredForOnline=no`, jadi `wlan0` tanpa kredensial tidak dianggap syarat online.

### Audio Bluetooth A2DP + USB

- **Audio HDMI/analog SC2 (S905X4) belum didukung** mainline 6.18; tidak ada driver audio
  SC2 di kernel/DTB devmfc. Karena itu audio dialihkan ke perangkat USB dan Bluetooth A2DP.
- Paket Debian Trixie arm64 di `files/extra-debs/at01-audio-usb/` (22 deb, checksum
  `SHA256SUMS`): `bluez-alsa-utils`, `libasound2-plugin-bluez`, `usbutils`, dan dependensi.
- Unit `bluealsa.service` + `bluealsa-aplay.service` di-enable lewat `bluetooth.target.wants`.
- Audio USB memakai modul kernel `snd-usb-audio` yang sudah ada (autoload via udev).
- Verifikasi: `systemctl status bluealsa`, `bluealsa-cli list-pcms`, pairing Bluetooth lalu
  `bluealsa-aplay --profile-a2dp <MAC>` atau `aplay -D bluealsa:DEV=<MAC>,PROFILE=a2dp file.wav`.

### Thermal / CPUFreq

- DTB kustom menghapus node `cooling-maps/cpufreq-cooling_map` di `cpu-thermal` yang
  menyebabkan dmesg error `could not get #cooling-cells for /cpus/cpu@0`.
- Trip `cpu-passive`/`cpu-hot`/`cpu-critical` dan `cooling_device0` (GPU devfreq) tetap ada.
- CPUFreq tidak diaktifkan: kernel 6.18 belum punya driver clock CPU SC2; tidak ada OPP
  palsu yang ditambahkan ke node CPU.

### USB host

- Paket `usbutils` menyediakan `lsusb`, `usb-devices`, `usbhid-dump`, `usbreset`.
- Root hub xHCI USB2 (480M) dan USB3 (5000M) sudah aktif; driver `USB_XHCI_HCD`,
  `USB_STORAGE`, `USB_UAS`, `USB_HID` built-in.

### Cleanup image

- Cache `.deb` (`/var/cache/apt/archives`) dan lists apt (`/var/lib/apt/lists`) dihapus;
  jalankan `apt-get update` dulu bila ingin memasang paket baru.
- `apt-daily.timer`, `apt-daily-upgrade.timer`, `unattended-upgrades.service` dinonaktifkan
  dan `/etc/apt/apt.conf.d/20auto-upgrades` diset `"0"` untuk Update-Package-Lists dan
  Unattended-Upgrade.
- Timezone `Asia/Jakarta` (WIB).

## Cara build

1. Buka tab **Actions** repo ini.
2. Pilih workflow **Build devmfc Debian Trixie AT01 image (WiFi + IR + BT)** -> **Run workflow**.
3. Isi:
   - `devmfc_tag`: default `v6.18.64`
   - `create_release`: `true` untuk membuat/meng-update GitHub Release
4. Tunggu ±5-10 menit. Hasil:
   - **GitHub Release** tag `image-<devmfc_tag>-at01`, berisi:
     - `Devmfc_Debian-Trixie_<kver>-meson64_Minimal-<tanggal>_AT01-WiFi-IR-BT.img.xz`
     - `.img.xz.sha256`
   - **Artifact** workflow dengan nama file image yang sama.

Saat release sudah ada, aset lama (mis. image `AT01-WiFi` versi sebelumnya) dihapus
otomatis agar release hanya berisi image terbaru.

Workflow butuh izin menulis release. Jika gagal saat membuat release, buka
**Settings -> Actions -> General -> Workflow permissions** lalu pilih
**Read and write permissions**.

### Mendukung kernel lebih baru

Modul `.ko` dan DTB kustom terikat versi kernel. Repo ini menyertakan prebuilt untuk
`6.18.64-meson64`:

- `prebuilt/6.18.64-meson64/` (`uwe5621_bsp_sdio.ko`, `sprdwl_ng.ko`, `sprdbt_tty.ko`)
- `files/boot/dtb-6.18.64-meson64/amlogic/meson-sc2-ah212-generic-at01-ir.dtb`

Untuk tag devmfc dengan kernel lebih baru, tambahkan modul hasil build kernel tersebut ke
`prebuilt/<versi-kernel>/` dan DTB IR ke `files/boot/dtb-<versi-kernel>/amlogic/`, push,
lalu jalankan workflow dengan `devmfc_tag` yang sesuai. Script akan menolak build jika
vermagic modul atau DTB kustom untuk kernel tersebut tidak cocok/tidak ditemukan.

## Isi repo

| Path | Keterangan |
|---|---|
| `.github/workflows/build-image.yml` | Workflow manual (`workflow_dispatch`) |
| `scripts/build-image.sh` | Unduh + decompress + inject rootfs + boot + `depmod` (qemu) + recompress |
| `files/lib/firmware/unisoc/` | `wcnmodem.bin`, `bt_configure_pskey.ini` (patch Park bit), `bt_configure_rf.ini` |
| `files/vendor/etc/wifi_56630001_3ant.ini` | Kalibrasi RF WiFi |
| `files/etc/modules-load.d/` | `wifi-uwe5621.conf`, `bt-sprdbt.conf` |
| `files/etc/ztab` | Konfigurasi zram (hanya swap; entri log dinonaktifkan) |
| `files/etc/tmpfiles.d/zram-config-log.conf` | Membuat direktori log zram saat boot |
| `files/etc/modprobe.d/cfg80211.conf` | `ieee80211_regdom=ID` |
| `files/etc/systemd/system/systemd-networkd-wait-online.service.d/10-at01.conf` | Drop-in wait-online (`--any --timeout=5`) |
| `files/etc/systemd/network/20-wlan0.network.d/10-required-for-online.conf` | `RequiredForOnline=no` untuk `wlan0` |
| `files/etc/systemd/system/btattach-at01.service` | Unit attach Bluetooth (`btattach`) |
| `files/etc/rc_keymaps/at01-remote.toml` | Keymap IR remote B043 + LM-B02 |
| `files/extra-debs/ir-keytable_1.30.1-1_arm64.deb` | Paket `ir-keytable` Debian Trixie (arm64) |
| `files/extra-debs/at01-audio-usb/` | 22 paket Debian Trixie arm64: `bluez-alsa-utils`, `libasound2-plugin-bluez`, `usbutils` + dependensi, dengan `SHA256SUMS` |
| `files/boot/box-config/box-at01.config` | Konfigurasi box AT01 untuk bootloader devmfc |
| `files/boot/dtb-6.18.64-meson64/amlogic/...-at01-ir.dtb` | DTB kustom: node IR, tanpa cooling-map cpufreq yang rusak |
| `prebuilt/6.18.64-meson64/` | Modul siap pakai untuk kernel `6.18.64-meson64` |
| `src/uwe5631-aml/` | Source driver WiFi + BSP vendor (referensi; GPLv2) |
| `src/uwe5622-bt/` | Source `sprdbt_tty` (adaptasi armbian/uwe5622, patch pencarian firmware `unisoc/`, GPL-2.0) |

## Flash & boot

1. Unduh `.img.xz` dari halaman Release, verifikasi SHA256.
2. Tulis ke SD card / USB flashdisk (Balena Etcher, Rufus, 7-Zip + Win32DiskImager,
   atau `xz -dc file.img.xz | sudo dd of=/dev/sdX bs=4M status=progress`).
3. Boot box dengan menahan tombol reset/update seperti biasa (lihat README devmfc).
4. Login default devmfc: user `root`, password `tvbox`.

## Konek WiFi manual

Image devmfc Debian Trixie memakai `wpa_supplicant` + `systemd-networkd` (bukan
NetworkManager, jadi tidak ada `nmtui`/`nmcli`). Helper resmi devmfc sudah ada di image:

```bash
cd /root
./wifi-connect.sh
```

Pilih nomor SSID, masukkan password, tunggu sampai muncul `Ready. Wifi address: ...`.
Script menyimpan konfigurasi di `/root/wpa_supplicant.conf` (symlink
`/etc/wpa_supplicant/wpa_supplicant-wlan0.conf` mengarah ke sana).

Verifikasi driver sebelum konek:

```bash
lsmod | grep -E 'uwe5621|sprdwl'   # harus muncul uwe5621_bsp_sdio dan sprdwl_ng
iw dev                             # harus ada interface wlan0
dmesg | grep -i 'WCN:' | tail
```

## Memakai IR remote

Keymap dimuat otomatis saat boot. Cek keymap dan uji tombol:

```bash
ir-keytable -s rc0                 # harus menampilkan keymap at01-remote
ir-keytable -t -s rc0              # arahkan remote ke box lalu tekan tombol
```

Jika `ir-keytable -t` menampilkan scancode/keycode, remote sudah terbaca kernel. Keymap
mencakup remote B043 asli (NEC address `0x08`/`0xf7`) dan LM-B02 (NECX `0x09f7`/`0xf709`).

## Memakai Bluetooth

Setelah boot, `btattach-at01.service` dan `bluetooth.service` sudah berjalan dan
controller `hci0` siap:

```bash
systemctl status btattach-at01.service bluetooth.service
hciconfig hci0                     # harus UP RUNNING
bluetoothctl                       # atau bluetoothctl show untuk cek controller
```

Pairing perangkat (headset, speaker, gamepad, dll.) lewat `bluetoothctl`:

```text
power on
agent on
default-agent
scan on
pair XX:XX:XX:XX:XX:XX
trust XX:XX:XX:XX:XX:XX
connect XX:XX:XX:XX:XX:XX
```

Nama controller mengikuti hostname (`tvbox` secara default). Jika ingin mengubah nama:

```bash
bluetoothctl system-alias "AT01"
```

## Memakai audio (Bluetooth A2DP & USB)

Audio HDMI/analog SC2 (S905X4) belum didukung mainline 6.18. Gunakan speaker/headset
Bluetooth A2DP atau USB sound card/headset.

Bluetooth A2DP (BlueALSA):

```bash
systemctl status bluealsa bluealsa-aplay
bluetoothctl devices                          # catat MAC speaker/headset
bluealsa-cli list-pcms                        # daftar PCM Bluetooth
bluealsa-aplay --profile-a2dp XX:XX:XX:XX:XX:XX   # streaming ke perangkat A2DP
# atau lewat ALSA langsung:
aplay -D bluealsa:DEV=XX:XX:XX:XX:XX:XX,PROFILE=a2dp /path/file.wav
```

Audio USB: colok USB sound card/headset, lalu cek:

```bash
dmesg | grep -i usb | tail
aplay -l
speaker-test -D plughw:1,0 -t sine -f 440 -l 1
```

## Memakai USB host

```bash
lsusb
lsusb -t
```

## Catatan

- Modul WiFi dan Bluetooth dimuat otomatis saat boot lewat `systemd-modules-load`;
  `btattach-at01.service` berjalan di background (`Type=simple`) sehingga tidak menahan
  boot.
- Warning `netdevice: wlan0: Incorrect netdev->dev_addr` di dmesg bersifat non-fatal.
- Jika setelah konek WiFi sekali Anda ingin boot berikutnya tidak otomatis mencoba WiFi,
  hapus `/root/wpa_supplicant.conf` atau matikan `wpa_supplicant@wlan0.service`.
- Pairing Bluetooth disimpan BlueZ di `/var/lib/bluetooth` pada rootfs.
- `apt` di image sudah dibersihkan (cache dan lists kosong) serta auto-upgrade dimatikan;
  jalankan `apt-get update` sebelum memasang paket baru via `apt`.
- Audio HDMI/analog SC2 belum didukung; audio tersedia lewat USB dan Bluetooth A2DP.
- CPUFreq belum aktif (kernel 6.18 belum punya driver clock CPU SC2); thermal trip
  critical/hot dan GPU devfreq cooling tetap berjalan.
- Rollback IR (kembali ke DTB generik `s905x4_generic`, IR nonaktif; WiFi & Bluetooth di
  rootfs tetap jalan):

  ```bash
  cp /boot/boot.config.bak-at01 /boot/boot.config
  cp /boot/box-config/box-s905x4_generic.config.bak-at01 /boot/box-config/box-s905x4_generic.config
  rm -f /boot/dtb-6.18.64-meson64/amlogic/meson-sc2-ah212-generic-at01-ir.dtb
  rm -f /boot/box-config/box-at01.config
  sync
  reboot
  ```

  Alternatif cepat: edit `/boot/boot.config`, ganti baris `box=at01` kembali menjadi
  `box=s905x4_generic`, lalu reboot.
- Sumber driver WiFi: `uwe5631-aml` (GPLv2, via diskusi devmfc #240), firmware & ini
  diambil dari perangkat Advan AT01. Source `sprdbt_tty` di `src/uwe5622-bt/` diadaptasi
  dari `armbian/uwe5622` (GPL-2.0) dengan patch urutan pencarian firmware
  (`<name>` -> `unisoc/<name>` -> `uwe5622/<name>`); `bt_init.c` mengirim PSKEY/RF/enable
  vendor saat rfkill menyalakan Bluetooth.
