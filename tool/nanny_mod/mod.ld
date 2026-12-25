SECTIONS { . = 0x100FFA00; .text : { *(.text.hook) *(.text*) *(.rodata*) } }
