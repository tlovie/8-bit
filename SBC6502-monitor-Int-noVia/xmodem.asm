; -----------------------------------------------------------------------------
; XMODEM Routine - Tom Lovie 2026.12.26
; Version 0.1 - Initial test verson that eliminates Buffer and uses RX buffer
;------------------------------------------------------------------------------
BIOS_ReadChar	= $FFF1
BIOS_Scan_input = $FFF4 
BIOS_FlushRx 	= $FFE2
BIOS_WriteChar 	= $FFF7
BIOS_PeekCharOffset = $FFDF

; XMODEM Constants
SOH = $01
STX = $02
EOT = $04
ACK = $06
NAK = $15
CAN = $18
ESC = $1B
CR  = $0D
LF  = $0A
CRC_REQ = "C"
XM_HANDSHAKE_TIMEOUT = 3
XM_HANDSHAKE_RETRIES = 10
XM_CHAR_TIMEOUT  = 1
XM_BLOCK_TIMEOUT = 10
XM_MAX_ERRORS    = 10

;------------------------------------------------------------
; XM_Receive
;
; Receive a binary file using XMODEM-CRC.
;
; Input:
;   DST     = destination address, little endian
;
; Output:
;   C = 1   transfer completed successfully
;   C = 0   transfer aborted or failed
;   DST     next destination address
;
; Destroys:
;   A, X, Y
;
; Requires:
;   Interrupts enabled
;   Decimal mode clear
;------------------------------------------------------------
XM_Receive:
        ; Initialize
		LDA	#00
		STA	ERR
		LDA	#01
		STA	BLK			; blkno starts at 1
		LDX	#XM_InitMsg-XM_Messages
		JSR	XM_PrintMsg
XM_Handshake:
		JSR	BIOS_FlushRx
		LDY	#XM_HANDSHAKE_RETRIES
XM_Handshake.loop:
		LDA	#CRC_REQ
		JSR	BIOS_WriteChar
		LDA	#XM_HANDSHAKE_TIMEOUT
		JSR	XM_GetByteTimed
		BCC	XM_Handshake.retry	; no char received
		CMP	#SOH
		BEQ     XM_ReceiveBlock
		CMP	#EOT
		BEQ	XM_Complete.LJ
		CMP	#CAN			; accept single cancel request here
		BEQ	XM_Abort		; known deviation from protocol
		CMP	#ESC
		BEQ	XM_Abort
		CMP	#STX
		BNE	XM_Handshake.retry
		JMP	XM_Cancel
XM_Handshake.retry:
		DEY
		BNE	XM_Handshake.loop

XM_Abort:
		JSR	XM_Purge
		LDX	#XM_AbortMsg-XM_Messages
		JSR	XM_PrintMsg
		CLC
		RTS
XM_Complete.LJ:
		JMP	XM_Complete

XM_ReceiveBlock:
		JSR	XM_GetCharTimed		; so A will have
		BCC	XM_Recover	
		STA	XM_BLK			; save temporarily
		JSR	XM_GetCharTimed		; A holds the block compliment
		BCC	XM_Recover
		EOR	#$FF			; EOR w FF to use compliment to calc actual block
		CMP	XM_BLK			 
		BNE	XM_Recover		
		CMP	BLK			; Validate against expected block
		BNE	XM_CheckSeq		; wrong block sent
		
XM_ReceiveData:
        ; Calculate CRC
		LDY	#$00			; start at zero offset
		STY	CRC			
		STY	CRC+1			; init CRC to zero at start
XM_RD.loop:	TYA
		JSR	XM_PeekByteTimed	; always waits up to 1 second
		BCC	XM_Recover
		JSR	XM_CrcCalc
		INY
		CPY	#$82			; receive $82 bytes which includes CRC
		BNE	XM_RD.loop		; keep going for $82 bytes
		LDA	CRC
		ORA	CRC+1
		BNE	XM_Recover

XM_CopyBlock:
        ; Copy verified data
		LDY	#$00
		LDX	RD_RPTR
XM_CB.loop:
		LDA	SER_RBUF,X		; read direct from the SER_BUF
		INX				; Would need to use BIOS_ReadChar
		STA	(DST),Y			; different structure
		INY
		BPL	XM_CB.loop		; bit 7
		JSR	BIOS_FlushRx		; Acceptable since CRC is here, and XM is stop and wait
		CLC
		TYA				; Y will have #$80
		ADC	DST	
		STA	DST
		BCC	XM_SendACK		; no carry so branch to ACK
		INC	DST+1

XM_SendACK:
        ; Acknowledge packet
		LDA	#$00
		STA	ERR			; reset consecutive errors
		INC	BLK			; increment expected next block number
XM_WriteACK:	LDA	#ACK
		JSR	BIOS_WriteChar

XM_WaitBlock:
        ; Wait for next character
		LDA	#XM_BLOCK_TIMEOUT
		JSR	XM_GetByteTimed
		BCC	XM_Recover
		CMP	#SOH
		BEQ	XM_ReceiveBlock
		CMP	#EOT
		BEQ	XM_Complete
		CMP	#STX
		BEQ	XM_Cancel
		CMP	#CAN
		BNE	XM_Recover	; need 2 CAN
		JSR	XM_GetCharTimed
		BCC	XM_WaitBlock
		CMP	#CAN
		BEQ	XM_Abort.LJ

XM_Recover:
		JSR	XM_Purge		; will wait for 1 second of silence
		INC	ERR			; increment error counter
		LDA	ERR
		CMP	#XM_MAX_ERRORS
		BCC	XM_Recover.NAK
XM_Abort.LJ:	JMP	XM_Abort
XM_Recover.NAK:	LDA	#NAK
		JSR	BIOS_WriteChar
		JMP	XM_WaitBlock

XM_CheckSeq:
	; currently have block SEQ in A
		CMP	#$00			; need to revist this for migration to larger computer
		BEQ	XM_Abort.LJ		; never accept block 0
		SBC	BLK
		CMP	#$FF			; is the previous block
		BNE	XM_Cancel
		LDA	#$81
		JSR	XM_PeekByteTimed
		BCC	XM_Recover
		JSR	BIOS_FlushRx
		JMP	XM_WriteACK		; wait for a new block

XM_Cancel:
		LDA	#CAN
		JSR	BIOS_WriteChar
		JSR	BIOS_WriteChar
		JMP	XM_Abort

XM_Complete:
		LDA	#ACK
		JSR	BIOS_WriteChar
		JSR	XM_GetCharTimed
		LDX	#XM_CompleteMsg-XM_Messages
XM_PrintMsg:
		LDA	XM_Messages,X
		BEQ	XM_PrintMsg.end
		JSR	BIOS_WriteChar
		INX
		BNE	XM_PrintMsg
XM_PrintMsg.end:
		RTS
XM_Messages:
XM_InitMsg:	.byte	"X/crc <Esc> quits!", CR, LF, 0	
XM_AbortMsg:	.byte	CR, LF, "Upld Err!", CR, LF, 0	
XM_CompleteMsg:	.byte	CR, LF, "Upld OK!", CR, LF, 0	
	
        ; Return success
;------------------------------------------------------------
; XM_GetByteTimed
;
; Input:
;   A = timeout in seconds (0 = 256 seconds)
;
; Output:
;   C = 1 : Character received, returned in A
;   C = 0 : Timeout, A undefined
;
; Preserves: Y
; Destroys: X
;
; Requires:
;   Interrupts enabled
;   Decimal mode clear
;   Bios_Scan_input preserves A on unsuccessful read
;
; Timing calibrated for 1.8432 MHz
;   
;------------------------------------------------------------
XM_GetCharTimed:
		LDA	#XM_CHAR_TIMEOUT
XM_GetByteTimed:
		TAX			; save A
		TYA			; save Y
		PHA
		TXA			; retreive A
		LDY	#$6D
		LDX	#$00
XM_GBT.Loop:	
		JSR	BIOS_Scan_input	; non blocking call
		BCS	XM_TimedExit
		DEX
		BNE	XM_GBT.Loop
		DEY
		BNE	XM_GBT.Loop
		LDY	#$6D		
		SBC	#$00		; carry is currently clear
		CLC
		BNE	XM_GBT.Loop


XM_TimedExit:	TAX			; save A
		PLA			; retreive Y
		TAY
		TXA			; retreive A
		RTS
;------------------------------------------------------------
; XM_PeekByteTimed
;
; Input:
;   A : Desired offset
;
; Output:
;   C = 1 : Character received, returned in A
;   C = 0 : Timeout, A maintains original offset
;
; Preserves: Y
; Destroys: X
;
; Requires:
;   Interrupts enabled
;   Decimal mode clear
;   Bios_PeekCharOffset preserves A on unsuccessful read
;
; Timing calibrated for 1.8432 MHz
;   
;------------------------------------------------------------
XM_PeekByteTimed:
		TAX			; save A
		TYA			; save Y
		PHA
		TXA			; retreive A
		LDY	#$67
		LDX	#$00
XM_PBT.Loop:	
		JSR	BIOS_PeekCharOffset	; non blocking call
		BCS	XM_TimedExit
		DEX
		BNE	XM_PBT.Loop
		DEY
		BNE	XM_PBT.Loop

		BCC	XM_TimedExit	; shared exit routine with XM_GetByteTimed
;------------------------------------------------------------
; XM_Purge
;
; Discard buffered and incoming characters until
; approximately one second of silence has elapsed.
;
; Input:
;   None
;
; Output:
;   C = 0 : Quiet period established
;
; Preserves: Y
; Destroys: A, X
;
; Additional zero page: None
;------------------------------------------------------------
XM_Purge:
		JSR	BIOS_FlushRx
XM_Purge.go:
		JSR	XM_GetCharTimed
		BCS	XM_Purge.go
		RTS

; -----------------------------------------------------------------------------
; CRC Calculation routine for XMODEM
; Consumes byte in A
; Uses X register and destroys it
; Return value in CRC ZP in Little Endian
; Maintaines high byte in A mostly.
; -----------------------------------------------------------------------------
XM_CrcCalc:
        	EOR     CRC+1
        	LDX     #$08
BitLoop:
        	ASL     CRC
        	ROL     A
        	BCC     Skip
        	EOR     #$10
        	PHA
        	LDA     CRC
        	EOR     #$21
        	STA     CRC
        	PLA
Skip:
        	DEX
        	BNE     BitLoop
        	STA     CRC+1
        	RTS

