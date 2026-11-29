bits 16
org 0x7C00

start:
    cli
    xor ax, ax
    mov ds, ax
    mov ss, ax
    mov sp, 0x7C00
    sti

    mov [boot_drive], dl    ; Save BIOS boot drive number

    ; Set video mode 13h (320x200, 256 colors)
    mov ax, 0x0013
    int 0x10

    ; Blank VGA screen output (QEMU & real VGA check 0x3C0 bit 5)
    mov dx, 0x3DA
    in al, dx               ; Reset 0x3C0 flip-flop to index mode
    mov dx, 0x3C0
    xor al, al              ; Bit 5 = 0 -> blank display
    out dx, al

    ; Point ES:DI to VGA video memory (0xA000:0000)
    mov ax, 0xA000
    mov es, ax
    xor di, di
    cld

; ===================================================================
;              STREAMING LZ77 DECOMPRESSOR (VineMEMZ)
; ===================================================================

readcommand:
    call read_next_byte     ; AL = next compressed byte (jumps to compressorDone on EOF)
    cmp al, 128
    jae newdata
    ; Fall through to olddata

olddata:
    mov ah, 0
    cmp al, 64
    jb .xxx

    and al, 63
    mov ah, al
    call read_next_byte     ; Low byte of 14-bit length (AH preserved)

.xxx:
    mov cx, ax              ; CX = match length
    call read_next_byte     ; Low byte of 16-bit distance
    mov bl, al
    call read_next_byte     ; High byte of 16-bit distance
    mov bh, al

    mov si, di
    sub si, bx              ; SI = DI - distance (inside ES = 0xA000)

.oldnextbyte:
    mov al, [es:si]         ; Read back-reference from video memory
    inc si
    stosb                   ; Write to ES:DI
    loop .oldnextbyte

    jmp readcommand

newdata:
    and al, 127
    mov cl, al              ; Copy (AL & 127) + 1 literal bytes

.newnextbyte:
    call read_next_byte
    stosb

    dec cl
    cmp cl, -1
    jne .newnextbyte
    jmp readcommand

; ===================================================================
;                PALETTE SETUP & DISPLAY IMAGE
; ===================================================================

compressorDone:
    mov ax, 0xA000
    mov ds, ax
    xor si, si

    ; Read color table length (1 byte)
    xor ax, ax
    lodsb
    mov cx, ax
    jcxz .skip_palette

    xor bx, bx              ; Start at DAC color index 0
.setcolor:
    mov dx, 0x3C8
    mov al, bl
    out dx, al
    inc bx

    mov dx, 0x3C9
    lodsb
    out dx, al
    lodsb
    out dx, al
    lodsb
    out dx, al

    loop .setcolor

.skip_palette:
    ; Shift the 64,000 pixels from 0xA000:SI down to 0xA000:0000
    xor di, di
    mov cx, 32000
    rep movsw

    ; Re-enable VGA screen output now that palette & pixels are ready
    mov dx, 0x3DA
    in al, dx               ; Reset 0x3C0 flip-flop to index mode
    mov dx, 0x3C0
    mov al, 0x20            ; Bit 5 = 1 -> enable display
    out dx, al

.halt:
    cli
    hlt
    jmp .halt

; ===================================================================
;                   SEQUENTIAL SECTOR READING
; ===================================================================

; Returns next compressed byte in AL; jumps to compressorDone at EOF
read_next_byte:
    pusha
    sub dword [file_size], 1
    jc .eof

    mov ax, [sector_ptr]
    cmp ax, SECTOR_SIZE
    jb .in_sector

    mov word [sector_ptr], 0
    inc word [sector_idx]
    call read_sector

.in_sector:
    mov si, READ_BUFFER
    add si, [sector_ptr]
    mov al, [si]
    inc word [sector_ptr]

    mov bp, sp
    mov [bp+14], al         ; Overwrite saved AL on stack
    popa
    ret

.eof:
    popa
    pop ax                  ; Discard return address
    jmp compressorDone

read_sector:
    push ds
    push es
    mov dl, [boot_drive]
    mov si, dap
    mov ah, 0x42            ; BIOS extended read (LBA)
    int 0x13
    pop es
    pop ds
    jc read_error
    ret

read_error:
    cli
    hlt
    jmp read_error

; ===================================================================
;                               DATA
; ===================================================================

SECTOR_SIZE equ 512
READ_BUFFER equ 0x8000      ; 512-byte sector buffer in RAM (0x8000..0x81FF)

boot_drive: db 0
sector_ptr: dw SECTOR_SIZE  ; Forces LBA sector 1 to load on the first byte

dap:
    db 16                   ; Size of DAP
    db 0                    ; Reserved
    dw 1                    ; Number of sectors to read
    dw READ_BUFFER          ; Offset
    dw 0x0000               ; Segment
sector_idx:
    dq 0                    ; Incremented to 1 before first read (sector 0 = MBR)

; Pad up to offset 506 (0x1FA) so file_size is always at a fixed position
times (SECTOR_SIZE - 6) - ($ - $$) db 0
file_size:  dd end_of_file - comp   ; Offset 506..509 (0x1FA..0x1FD)
            dw 0xAA55               ; Offset 510..511 (0x1FE..0x1FF)

; Compressed image data goes right after the MBR (starting at LBA sector 1)
comp:
    incbin "image.bin"
end_of_file:

; Pad disk image for extra space
times 100 * SECTOR_SIZE - ($ - $$) db 0