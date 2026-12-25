;----------------------------------------------------------------------
; reset.asm  -  65C02 reset, IRQ/BRK dispatcher and ROM entry points
;
; ROM:      $F800-$FFFF; this module occupies the final ROM page.
; CPU:      W65C02, with IRQ and BRK sharing the $FFFE vector.
; VIA:      $C000; ACIA: $E000.
;
; IRQ ownership:
;   BIOS handles the ACIA and the final RTI.
;   RAM applications optionally service VIA interrupts using a callback
;   at USER_IRQ_VEC; that callback MUST return using RTS.
;
; Compatibility: legacy labels are retained as zero-byte aliases.
; Requires the refactored ACIA_6850.asm definitions.
;----------------------------------------------------------------------

;----------------------------------------------------------------------
; Application IRQ hook (BIOS-owned zero-page locations)
;----------------------------------------------------------------------

USER_IRQ_EN     = $FA           ; Zero disables the user callback
USER_IRQ_VEC    = $F9           ; Two bytes: low at $F9, high at $FA

;----------------------------------------------------------------------
; SYS_Reset
;
; Cold-start the monitor and ACIA, leaving the user hook disabled.
;----------------------------------------------------------------------

SYS_Reset:
        SEI
        CLD
        LDX     #$FF
        TXS

        STZ     ACIA_RX_WR_PTR
        STZ     ACIA_RX_RD_PTR
        STZ     ACIA_TX_WR_PTR
        STZ     ACIA_TX_RD_PTR
        STZ     USER_IRQ_EN

        JSR     ACIA_Init
        CLI
        JMP     MON_Boot

;----------------------------------------------------------------------
; IRQ_Entry
;
; IRQ and BRK share the processor vector. Preserve the original A in
; the monitor's ACC workspace, inspect the stacked B flag, then use
; a cooperative RAM hook for IRQs before servicing the BIOS ACIA.
;
; On hardware IRQ: restores A, X, Y; final return is RTI.
; On BRK: passes control to the existing monitor BRK routine.
;----------------------------------------------------------------------

IRQ_Entry:
        STA     MON_REG_A
        PLA                             ; Inspect stacked processor status
        PHA
        AND     #$10                    ; B = 1 on BRK
        BNE     IRQ_Break

        LDA     MON_REG_A
        PHA
        PHX
        PHY

        LDA     USER_IRQ_EN
        BEQ     IRQ_CheckACIA
        JSR     IRQ_CallUser            ; Application callback ends in RTS

IRQ_CheckACIA:
        LDA     ACIA_STATUS
        BPL     IRQ_Return              ; No ACIA IRQ pending
        AND     #$01
        BNE     IRQ_ACIA_Receive        ; Receive data ready

        LDA     ACIA_CTRL_SHADOW
        AND     #$60
        CMP     #$20
        BNE     IRQ_Return              ; TX interrupt not enabled

        LDA     ACIA_STATUS
        AND     #$02
        BEQ     IRQ_Return              ; Transmit data register busy

IRQ_ACIA_Transmit:
        LDX     ACIA_TX_RD_PTR
        CPX     ACIA_TX_WR_PTR
        BEQ     IRQ_ACIA_TxIdle         ; Queue has drained

        LDA     ACIA_TX_BUFFER,X
        STA     ACIA_DATA
        INX
        TXA
        AND     #$3F                    ; Wrap 64-byte transmit ring
        STA     ACIA_TX_RD_PTR
        BRA     IRQ_Return

IRQ_ACIA_TxIdle:
        LDA     ACIA_CTRL_SHADOW
        AND     #%10011111              ; Disable transmit interrupt
        STA     ACIA_CTRL               ; Keep original operation order
        STA     ACIA_CTRL_SHADOW
        BRA     IRQ_Return

IRQ_ACIA_Receive:
        LDX     ACIA_RX_WR_PTR
        LDA     ACIA_DATA
        STA     ACIA_RX_BUFFER,X
        INX
        CPX     ACIA_RX_RD_PTR          ; Full? Preserve unread bytes
        BEQ     IRQ_Return              ; Drop incoming byte, no publish
        STX     ACIA_RX_WR_PTR          ; 256-byte index wraps naturally

IRQ_Return:
        PLY
        PLX
        PLA

IRQ_NmiReturn:
        RTI

IRQ_Break:
        LDA     #$7F
        STA     VIA_IRQ_ENABLE         ; Disable application VIA IRQs
        STZ     USER_IRQ_EN            ; Protect monitor from stale hook
        JMP     MON_HandleBRK

;----------------------------------------------------------------------
; IRQ_CallUser
;
; The caller uses JSR. The indirect JMP enters the RAM callback, whose
; RTS returns to IRQ_CheckACIA. The BIOS retains responsibility for RTI.
;----------------------------------------------------------------------

IRQ_CallUser:
        JMP     (USER_IRQ_VEC)

;----------------------------------------------------------------------
; Fixed BIOS entry points and CPU vectors: DO NOT MOVE.
;----------------------------------------------------------------------

        *=      $FFE2

ROM_FlushRx:
        JMP     ACIA_FlushRx
ROM_RxAvailable:
        JMP     ACIA_RxAvailable
ROM_TxAvailable:
        JMP     ACIA_TxAvailable
ROM_TryWriteChar:
        JMP     ACIA_TryWriteChar
ROM_PeekChar:
        JMP     ACIA_PeekChar

; Existing entries remain at $FFF1, $FFF4, $FFF7.

ROM_ReadChar:
        JMP     ACIA_ReadChar
ROM_TryReadChar:
        JMP     ACIA_TryReadChar
ROM_WriteChar:
        JMP     ACIA_WriteChar

        .WORD   IRQ_NmiReturn           ; $FFFA: NMI
        .WORD   SYS_Reset               ; $FFFC: Reset
        .WORD   IRQ_Entry               ; $FFFE: IRQ/BRK

