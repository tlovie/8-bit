;
; compile the sections of the OS
;
; vasm command:  ../../vasm/vasm6502_oldstyle -c02 -dotdir -Fbin -o sbc.rom -L sbc.lst sbc.asm
;
; 2K rom with origin at 0xF800
	*=$F800

 	.include xmodem-rec.asm	   ; xmodem receive command
	
      	.include ACIA_6850_extended.asm	   ; ACIA init (19200,n,8,1)

	.include SbcOS.asm         ; OS
 
	.include reset_extended.asm         ; Reset & IRQ handler

