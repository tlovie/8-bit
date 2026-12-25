;----------------------------------------------------------------------
; ACIA_6850.asm  -  Motorola 68B50 serial interface
;
; CPU:       W65C02 at 1.8432 MHz
; ACIA:      $E000 (control/status), $E001 (transmit/receive)
; Serial:    19200 baud, 8 data bits, no parity, 1 stop bit
; Clock:     VIA Timer 2 + free-running shift register, CB2 output
;
; The VIA shifts an alternating $55 pattern to CB2 at 307200 Hz.
; The ACIA divides this input clock by 16 to produce 19200 baud.
; Timer 1 is not used by this module.
;
; Public routines: ACIA_Init, ACIA_ReadChar, ACIA_TryReadChar,
;                  ACIA_WriteChar, ACIA_PeekChar, ACIA_TryWriteChar,
;                  ACIA_TxAvailable, ACIA_RxAvailable, ACIA_FlushRx
;
; The legacy symbols at the end of this file preserve compatibility
; with reset.asm, SbcOS.asm, and xmodem-rec.asm.
;----------------------------------------------------------------------

;----------------------------------------------------------------------
; Hardware registers
;----------------------------------------------------------------------

VIA_PORTB_DDR        = $C002
VIA_T2CL             = $C008
VIA_T2CH             = $C009
VIA_SHIFT_REG        = $C00A
VIA_AUX_CTRL         = $C00B
VIA_IRQ_ENABLE       = $C00E

ACIA_CTRL            = $E000     ; Write-only interpretation
ACIA_STATUS          = $E000     ; Read-only interpretation
ACIA_DATA            = $E001     ; Transmit data / receive data

;----------------------------------------------------------------------
; BIOS-owned RAM
;----------------------------------------------------------------------

ACIA_CTRL_SHADOW     = $FB
ACIA_TX_RD_PTR       = $FC
ACIA_TX_WR_PTR       = $FD
ACIA_RX_RD_PTR       = $FE
ACIA_RX_WR_PTR       = $FF

ACIA_RX_BUFFER       = $0200     ; 256-byte circular receive buffer
ACIA_TX_BUFFER       = $0384     ; 64-byte circular transmit buffer

ACIA_TX_MASK         = $3F       ; TX indexes are restricted to 0..63
ACIA_TX_IRQ_ENABLE   = $20       ; Transmit-interrupt enable field

;----------------------------------------------------------------------
; ACIA_Init
;
; Initialize the VIA-generated clock and the 68B50.
;
; Input:     None
; Returns:   None
; Preserves: X, Y
; Notes:     Intended for reset-time initialization. Disables all
;            VIA interrupts, but does not disable CPU interrupts.
;----------------------------------------------------------------------

ACIA_Init:
        LDA     #$7F
        STA     VIA_IRQ_ENABLE          ; Disable VIA interrupt sources
        LDA     #$10
        STA     VIA_AUX_CTRL            ; Shift out continuously using T2
        LDA     #$01
        STA     VIA_T2CL                ; CB2 clock: 307200 Hz from $55
        LDA     #$55
        STA     VIA_SHIFT_REG           ; Alternating zero and one bits
        LDA     #$03
        STA     ACIA_CTRL               ; Master reset
        LDA     #$95
        STA     ACIA_CTRL               ; 19200 baud, 8N1, RX IRQ on
        STA     ACIA_CTRL_SHADOW
        RTS

;----------------------------------------------------------------------
; ACIA_ReadChar
;
; Wait for one character in the BIOS receive ring and return it.
;
; Returns:   A = received character, C = 1
; Preserves: X, Y
; Notes:     Blocking; requires ACIA receive interrupts to run.
;----------------------------------------------------------------------

ACIA_ReadChar:
        JSR     ACIA_TryReadChar
	BCC     ACIA_ReadChar
        RTS

;----------------------------------------------------------------------
; ACIA_TryReadChar
;
; Try once to remove a character from the receive ring.
;
; Returns:   C = 1: A contains a character
;            C = 0: no character available (A unchanged)
; Preserves: X, Y
;----------------------------------------------------------------------

ACIA_TryReadChar:
        JSR     ACIA_PeekChar
        BCC     ACIA_TryReadDone
        INC     ACIA_RX_RD_PTR
ACIA_TryReadDone:
        RTS

;----------------------------------------------------------------------
; ACIA_PeekChar - next RX byte, without consuming it.
; C=1 and A=byte; C=0 and A unchanged if empty. X,Y preserved.
; Foreground single-consumer API (not for concurrent IRQ consumers).
;----------------------------------------------------------------------

ACIA_PeekChar:
        PHX
        LDX     ACIA_RX_RD_PTR
        CPX     ACIA_RX_WR_PTR
        CLC
        BEQ     ACIA_Rx_Exit
        LDA     ACIA_RX_BUFFER,X
        SEC
ACIA_Rx_Exit:
        PLX
        RTS

;----------------------------------------------------------------------
; ACIA_WriteChar
;
; Queue A for interrupt-driven transmission.
;
; Input:     A = character to transmit
; Returns:   A unchanged
; Preserves: X, Y
; Notes:     Blocking when the 64-byte ring is full (63 usable slots).
;            Requires ACIA transmit interrupts to be serviceable.
;            Enables TX IRQs only on transition from disabled to
;            enabled; the BIOS IRQ handler disables them when empty.
;----------------------------------------------------------------------

ACIA_WriteChar:
        JSR     ACIA_TryWriteChar
        BCC     ACIA_WriteChar
        RTS

;----------------------------------------------------------------------
; ACIA_TryWriteChar - nonblocking transmit enqueue.
; A=byte; returns C=1 queued, C=0 full. A,X,Y preserved.
; Single foreground producer; not reentrant. IRQ drains TX ring.
; No pointer publication or hardware change on full.
;----------------------------------------------------------------------

ACIA_TryWriteChar:
        PHA
        PHX
        LDX     ACIA_TX_WR_PTR
        STA     ACIA_TX_BUFFER,X        ; Private, reserved slot
        INX
        TXA
        AND     #ACIA_TX_MASK
        CMP     ACIA_TX_RD_PTR
        BEQ     ACIA_Tx_Full
        STA     ACIA_TX_WR_PTR          ; Publish only after data write

        LDA     ACIA_CTRL_SHADOW
        BIT     #ACIA_TX_IRQ_ENABLE
        BNE     ACIA_Tx_Success
        ORA     #ACIA_TX_IRQ_ENABLE
        STA     ACIA_CTRL_SHADOW
        STA     ACIA_CTRL
ACIA_Tx_Success:
        SEC
        BRA     ACIA_Tx_Exit
ACIA_Tx_Full:
        CLC
ACIA_Tx_Exit:
        PLX
        PLA
        RTS

;----------------------------------------------------------------------
; ACIA_TxAvailable - free TX slots, 0..63 in A (not ACIA TDRE).
; X,Y preserved; processor flags restored (including decimal mode).
; Snapshot only: IRQ can free additional slots after observation.
;----------------------------------------------------------------------

ACIA_TxAvailable:
        PHP
        CLD
        LDA     ACIA_TX_RD_PTR
        CLC                             ; subtract an extra 1 for sentinel
        SBC     ACIA_TX_WR_PTR
        AND     #ACIA_TX_MASK
        PLP
        RTS

;----------------------------------------------------------------------
; ACIA_RxAvailable - number of queued RX characters, 0..255 in A.
; X,Y preserved; processor flags restored (including decimal mode).
; Snapshot only: IRQ may enqueue additional bytes after observation.
; Requires RX IRQ full guard in reset.asm to distinguish full/empty.
;----------------------------------------------------------------------

ACIA_RxAvailable:
        PHP
        CLD
        LDA     ACIA_RX_WR_PTR
        SEC
        SBC     ACIA_RX_RD_PTR
        PLP
        RTS

;----------------------------------------------------------------------
; ACIA_FlushRx - discard RX bytes already published at snapshot.
; A,X,Y preserved; flags unspecified. Does not flush ACIA hardware.
; Bytes received after snapshot remain available. TX is untouched.
;----------------------------------------------------------------------

ACIA_FlushRx:
        PHA
        LDA     ACIA_RX_WR_PTR
        STA     ACIA_RX_RD_PTR
        PLA
        RTS
