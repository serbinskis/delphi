nasm -f bin bootloader.asm -o bootloader.img
qemu-system-x86_64 -drive format=raw,file=bootloader.img