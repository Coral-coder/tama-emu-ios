SECTIONS { . = MOD_AT; .text : { *(.text.hook) *(.text*) *(.rodata*) } }
