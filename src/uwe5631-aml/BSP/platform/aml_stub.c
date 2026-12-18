#include <linux/kernel.h>
#include <linux/module.h>

/*
 * Stub implementations untuk fungsi board-support Amlogic vendor kernel
 * yang tidak ada di kernel mainline devmfc. Power sequencing chip WiFi/BT
 * sudah ditangani otomatis oleh framework mmc-pwrseq-simple lewat device
 * tree (node sdio-pwrseq), sehingga fungsi manual berikut aman no-op.
 */

void extern_wifi_set_enable(int is_on)
{
	/* no-op: power sequencing sudah ditangani mmc-pwrseq-simple via DT */
}
EXPORT_SYMBOL(extern_wifi_set_enable);

void extern_bt_set_enable(int is_on)
{
	/* no-op: sama seperti extern_wifi_set_enable */
}
EXPORT_SYMBOL(extern_bt_set_enable);

void set_usb_wifi_power(int is_power)
{
	/* no-op: board ini pakai SDIO, bukan USB */
}
EXPORT_SYMBOL(set_usb_wifi_power);

int wifi_irq_num(void)
{
	/* driver pakai in-band SDIO IRQ (CONFIG_SDIO_INBAND_INT tidak aktif
	 * untuk config kita), nilai ini sebatas untuk memenuhi linking */
	return 0;
}
EXPORT_SYMBOL(wifi_irq_num);

int wifi_irq_trigger_level(void)
{
	return 0; /* 0 = GPIO_IRQ_LOW, sesuai definisi kita di wcn_boot.c/sdiohal_main.c */
}
EXPORT_SYMBOL(wifi_irq_trigger_level);

void sdio_reinit(void)
{
	/* no-op: rescan/reinit manual tidak diperlukan, ditangani mmc core */
}
EXPORT_SYMBOL(sdio_reinit);

void sdio_set_max_regs(unsigned int size)
{
	/* no-op: optimisasi ukuran request, aman diabaikan */
}
EXPORT_SYMBOL(sdio_set_max_regs);

#include <linux/mmc/host.h>
void mmc_power_up(struct mmc_host *host, u32 ocr)
{
	/* no-op: dead code, cabang ini hanya aktif bila pwrseq=false
	 * (tidak pernah terjadi untuk konfigurasi kita) */
}
EXPORT_SYMBOL(mmc_power_up);
