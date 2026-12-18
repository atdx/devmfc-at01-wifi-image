# devmfc AT01 WiFi image builder

Workflow GitHub Actions untuk membuat image **devmfc Debian Trixie minimal** yang sudah
mendukung WiFi **Unisoc UWE5621** di **Advan AT01 / Akari AX810**.

Image diambil dari rilis resmi [devmfc/debian-on-amlogic](https://github.com/devmfc/debian-on-amlogic)
lalu di-remaster (partisi rootfs ext4 dimodifikasi) di runner GitHub Actions:

- Driver WiFi: `uwe5621_bsp_sdio.ko` + `sprdwl_ng.ko` (prebuilt, vermagic cocok dengan kernel image)
- Firmware: `/lib/firmware/unisoc/wcnmodem.bin`
- Kalibrasi RF: `/vendor/etc/wifi_56630001_3ant.ini`
- Autoload modul saat boot: `/etc/modules-load.d/wifi-uwe5621.conf`
- **Tanpa auto-connect WiFi**: tidak ada kredensial, profil, atau script koneksi otomatis
  di dalam image. WiFi Anda konek manual setelah boot.
- Partisi boot (FAT) **tidak diubah** dari image resmi devmfc (auto-guess box sudah bekerja
  di AT01/AX810).

## Cara build

1. Buka tab **Actions** repo ini.
2. Pilih workflow **Build devmfc Debian Trixie AT01 WiFi image** -> **Run workflow**.
3. Isi:
   - `devmfc_tag`: default `v6.18.64`
   - `create_release`: `true` untuk membuat/meng-update GitHub Release
4. Tunggu Â±5-10 menit. Hasil:
   - **GitHub Release** tag `image-<devmfc_tag>-at01`, berisi:
     - `Devmfc_Debian-Trixie_<kver>-meson64_Minimal-<tanggal>_AT01-WiFi.img.xz`
     - `.img.xz.sha256`
   - **Artifact** workflow dengan nama file image yang sama.

Workflow butuh izin menulis release. Jika gagal saat membuat release, buka
**Settings -> Actions -> General -> Workflow permissions** lalu pilih
**Read and write permissions**.

### Mendukung kernel lebih baru

Modul `.ko` terikat versi kernel (`vermagic`). Repo ini menyertakan modul prebuilt untuk
`6.18.64-meson64` di `prebuilt/6.18.64-meson64/`. Jika kelak ingin build untuk tag devmfc yang kernelnya
lebih baru, tambahkan modul hasil build kernel tersebut ke `prebuilt/<versi-kernel>/`
(misal `prebuilt/6.19.1-meson64/`), push, lalu jalankan workflow dengan `devmfc_tag` yang sesuai.
Script akan menolak build jika vermagic modul tidak cocok.

## Isi repo

| Path | Keterangan |
|---|---|
| `.github/workflows/build-image.yml` | Workflow manual (`workflow_dispatch`) |
| `scripts/build-image.sh` | Script unduh + decompress + inject ke rootfs + `depmod` (qemu) + recompress |
| `files/` | Firmware, `wifi_56630001_3ant.ini`, `wifi-uwe5621.conf` |
| `prebuilt/6.18.64-meson64/` | Modul siap pakai untuk kernel `6.18.64-meson64` |
| `src/uwe5631-aml/` | Source driver (referensi; GPLv2) |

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

## Catatan

- Modul WiFi dimuat otomatis saat boot lewat `systemd-modules-load`; ini tidak menunggu
  koneksi WiFi sehingga tidak memperlambat boot.
- `wpa_supplicant@wlan0.service` diberi drop-in `ConditionPathExists` pada
  `/etc/wpa_supplicant/wpa_supplicant-wlan0.conf`, jadi saat belum ada profil WiFi unit
  ini di-skip (systemd tetap `running`, bukan `degraded`). Setelah `wifi-connect.sh`
  menyimpan profil, boot berikutnya bisa auto-connect.
- Jika setelah konek sekali Anda ingin boot berikutnya tidak otomatis mencoba WiFi,
  hapus `/root/wpa_supplicant.conf` atau matikan `wpa_supplicant@wlan0.service`.
- Warning `netdevice: wlan0: Incorrect netdev->dev_addr` di dmesg bersifat non-fatal.
- Bluetooth UWE5621 tidak termasuk.
- Sumber driver: `uwe5631-aml` (GPLv2, via diskusi devmfc #240), firmware & ini diambil
  dari perangkat Advan AT01.
