# Build sprdbt_tty.ko untuk kernel 6.18.64-meson64 (devmfc)
ccflags-y += -I$(src)/../unisocwcn/include
ccflags-y += -DOTT_UWE
ccflags-y += -DWOBLE_FUN
ccflags-y += -DCONFIG_TTY_OVERY_SDIO_BT_VENDOR_INIT

sprdbt_tty-objs := \
	tty.o \
	rfkill.o \
	lpm.o \
	woble.o \
	alignment/sitm.o \
	dump.o \
	bt_init.o

obj-m += sprdbt_tty.o