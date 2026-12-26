;	*** I/O Locations *******************************
;	*** 68B50 ACIA ************************
;    	68B50 is at $e000   $e000 Control/Status    $e001 Transmit/Receive
;    
; -- RTS pin on ACIA is output - ACIA is requesting to send data (request to send)
; -- CTS pin on ACIA is input - means that other end is ready to accept data (clear to send)
; -- DCD pin on ACIA is input - means that carrier is detected - tied low in hardware
; -- this is the old way that these signals were supposed to be interpreted, however
; -- the new way is more along the lines of this: set RTS low when able to receive
; -- respect CTS when sending data - the hardware might already do this.

ACIA_ctl = $e000		; ACIA control/status register		
ACIA_dat = $e001		; ACIA data register read/write

WR_RPTR  = $ff		; ring buffer location for received characters
RD_RPTR  = $fe
SER_RBUF = $0200		; Serial receive buffer - whole page
WR_TPTR  = $fd		; ring buffer location for transmit
RD_TPTR  = $fc
ACIA	 = $fb			; will store ACIA control setting here (shadow)
SER_TBUF = $0384		; currently 132 byte xmodem buffer at 0300 + 132 
ACIA1_init:     
		lda #%00000011 	; set CR1 and CR0 bits for master reset
		sta ACIA_ctl	;   store to ACIA control register 
		lda #%10010101	; Rx int(1), no Tx int(2), 8n1(3), /16(2)
		sta ACIA_ctl	; 1843200 / 12 / 16 = 9600
		sta ACIA	; also store to ACIA var in zp.
		rts

; Routine to read a character from Rx buffer - waits until a character is present
; Read character in A 
ACIA1_input:	jsr ACIA1_scan
		bcc ACIA1_input
		rts

; Routine to check if a character is waiting in Rx buffer - and return it
; set carry flag if char present otherwise clear carry flag
ACIA1_scan:	
		JSR	ACIA_PeekChar
		BCC	ACIA_TryReadDone
		INC	RD_RPTR
ACIA_TryReadDone:
		RTS


; Routine to write a character to output
; Char to transmit in A
; Preserves X,Y
; Blocking when 64-byte ring buffer is full (63 usable slots)
ACIA1_output:	JSR	ACIA_TryWriteChar
		BCC	ACIA1_output
		RTS

; Routine to send a character (Register A) on the ACIA
; Non blocking - adds char to ring buffer if space available
; Returns C=1 queued, C=0 full
; A, X, Y preserved
ACIA_TryWriteChar:
		pha		; a
		txa
		pha		; x
		tsx
		lda $0102, x	; retreive a
		ldx WR_TPTR	; load the TX buf location to x
		sta SER_TBUF,x  ; store A into the buffer
		inx		; increment the pointer
		txa		; transfer x to a because we need to trim it
		and #$3F	; keep only bottom 6 bits
		cmp RD_TPTR     ; compare to the Rd Tx pointer
		beq ACIA_Tx_Full ; no room 
		sta WR_TPTR	; store the pointer only if room
		lda ACIA 	; load ACIA_ctl shadow register
		and #%00100000	; check if its already enabled
		bne ACIA1_TX_I
		lda ACIA
		ora #%00100000	; turn on transmit data interrupt
		sta ACIA	; store back to zp first
		sta ACIA_ctl	; send to ACIA control after
ACIA1_TX_I:
		SEC
		BCS ACIA1_TX_done
ACIA_Tx_Full:   CLC
ACIA1_TX_done:	
		pla		; x
		tax
		pla		; a
		rts
		
;------------------------------------------------------------
; ACIA_PeekOffset
;
; Examine a character in the RX circular buffer without
; consuming it.
;
; Input:
;   A = zero-based offset from next unread character
;
; Output:
;   C = 1, A = requested character
;   C = 0, A unchanged if unavailable
;
; Preserves:
;   X, Y
;
; RX read and write pointers remain unchanged.
;------------------------------------------------------------
ACIA_PeekCharOffset:
		PHA		; desired offset in A
		TXA
		PHA		; save X
		CLC	
		PHP		; save flags and clear decimal mode
		CLD

		TSX
		LDA WR_RPTR
		SEC
		SBC RD_RPTR	; number of chars available
		CLC
		SBC $0103,X	; SBC with CLC will also decrement by 1
		BCC ACIA_PCO_Exit	; carry clear means offset too big

		LDA $0103,X	; retreive actual offset back
		CLC		
		ADC RD_RPTR	; add offset to read pointer
		TAX
		LDA SER_RBUF,X	
		TSX		; place sp in x
		STA $0103,X	; to update the character in stack
		PLP
		SEC
		BCS ACIA_PCO_ExitF
ACIA_PCO_Exit:  PLP		; restore flags
ACIA_PCO_ExitF:	PLA
		TAX		; to their orig values
		PLA
		RTS


; Routine to Peek at the next char waiting
; C=1 and A=byte; C=0 and A unchanged if empty.  X,Y preserved
; Could consider refactoring this to use ACIA_PeekCharOffset
ACIA_PeekChar:
		PHA
		TXA
		PHA
		LDX RD_RPTR
		CPX WR_RPTR
		CLC
		BEQ ACIA_Rx_Exit
		LDA SER_RBUF,X
		SEC
		TSX
		STA $0102,X
ACIA_Rx_Exit:
		PLA
		TAX
		PLA
		RTS

; Routine to Flush/Discard the Rx buffer
; A, X, Y preserved
; does not flush ACIA hardware
ACIA_FlushRX:
		PHA
		LDA WR_RPTR	; load Rx buffer write pointer
		STA RD_RPTR	; store Rx buffer read pointer
		PLA
		RTS

; Routine to read the number of characters available on RX ring buffer
; Answer is returned in A
; X, Y preserved
ACIA_RxAvailable:
		PHP
		CLD
		LDA WR_RPTR
		SEC
		SBC RD_RPTR
		PLP
		RTS

; Routine to read the number of characters available in the TX buffer
; Answer is returned in A
; X, Y preserved
ACIA_TxAvailable:
		PHP
		CLD
		LDA RD_TPTR
		CLC
		SBC WR_TPTR
		AND #$3F
		PLP
		RTS


