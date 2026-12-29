; ----------------- assembly instructions ---------------------------- 
;
;****************************************************************************
; Reset, Interrupt, & Break Handlers
;****************************************************************************
;               *= $FF00             ; put this in last page of ROM

;--------------Reset handler----------------------------------------------
Reset          sei                     ; diable interupts
               cld                     ; clear decimal mode                      
               ldx   #$ff              ;
               txs                     ; init stack pointer
	       inx
	       STX   BREAK_FLAG
	       stx   WR_RPTR		; rx write pointer - as $ff 
	       stx   RD_RPTR		; initialize the rx read pointer
	       stx   WR_TPTR		; tx write pointer
	       stx   RD_TPTR		; tx read pointer
               jsr   ACIA1_init	       ; init the I/O devices
               cli                     ; Enable interrupt system
               jmp  MonitorBoot        ; Monitor for cold reset                       
;
Interrupt      
		sta	IRQ_A		; store it in the accululator location
		pla			; get the p flags
		pha			; put pflags back
               and   #$10              ; mask BRK
               bne   BrkCmd            ; BRK CMD
		lda	IRQ_A
; other than BRK, interrupt handler uses a and x
		pha			; push a
		txa			; transfer x
		pha			; push x
; determine what caused the interrupt
; choices are Rx chr ready or Tx chr empty
	       lda  ACIA_ctl		; ACIA ctl register
	       and  #$01		; mask receive register full bit
	       bne  rd_chr_buf		; branch to handle read char and buffer
        ;       lda  ACIA_ctl
	;       and  #$02		; transmit register empty
	;       bne  tx_reg_empty	;
	;       bra  cleanup_exit
tx_reg_empty:  ldx RD_TPTR		; load the read location in the transmit buffer
	       cpx WR_TPTR		; compare to the write location 
	       beq  int_off 		; on zero buffer is empty - shut off interrupt
	       lda SER_TBUF,x		; non-zero - means there are characters to send
	       sta ACIA_dat		; send the char to TDR
	       inx 			; increment the pointer
	       txa			; transfer to A register
	       and #$3F			; keep only bottom 6 bits
	       sta RD_TPTR		; store it to TPTR location in zero page
	       bpl cleanup_exit		; bit 7 never set here - all done so exit isr
int_off:       lda ACIA			; load the ACIA config from zp
	       and #%10011111		; and with the mask to flip the bits for TX int
	       sta ACIA			; store back to zp
	       sta ACIA_ctl		; store to ACIA
	       bne cleanup_exit		; should always be non zero - all done so exit isr
		
rd_chr_buf:    
	       ldx   WR_RPTR		; load the WR_PTR pos 
	       lda   ACIA_dat		; load the serial data
	       sta   SER_RBUF,X		; store the serial data to the ring buf
               CMP   #$03
               BNE   rd_chr_cont
	       STA   BREAK_FLAG
rd_chr_cont:   inx			; increment the WR_PTR
	       CPX   RD_RPTR		; Full? preserve unread bytes
	       BEQ   cleanup_exit
	       stx   WR_RPTR		; store it back

cleanup_exit:  pla                     ; x
	       tax
               pla                     ; a
NMIjump        rti                     ; Null Interrupt return
BrkCmd         LDA	IRQ_A
               STA	ACC            ; A
               jmp   BRKroutine        ; patch in user BRK routine

;
;  NMIjmp      =     $FFFA             
;  RESjmp      =     $FFFC             
;  INTjmp      =     $FFFE             

               *=    $FFD9
ROM_Monitor:	JMP   Monitor
ROM_Xmodem:     JMP   XM_Receive
ROM_PeekCharOffset:
		JMP   ACIA_PeekCharOffset
ROM_FlushRx:	JMP   ACIA_FlushRx
ROM_RxAvailable:JMP   ACIA_RxAvailable
ROM_TxAvailable:JMP   ACIA_TxAvailable
ROM_TryWriteChar:
		JMP   ACIA_TryWriteChar
ROM_PeekChar:   JMP   ACIA_PeekChar

Input_chr:	jmp   ACIA1_input
Scan_input:	jmp   ACIA1_scan
Output:		jmp   ACIA1_output
               .word  NMIjump
               .word  Reset 
               .word  Interrupt
;end of file
