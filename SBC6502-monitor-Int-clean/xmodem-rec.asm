;----------------------------------------------------------------------
; xmodem-rec.asm  -  XMODEM/CRC receive loader for the 65C02 monitor
;
; Original implementation: Daryl Rictor & Ross Archer (August 2002).
; Reformatted for the 65C02 BIOS coding standard; protocol unchanged.
;
; The monitor invokes XMODEM_Receive to upload an .o64 image. The
; first two bytes of the first 128-byte payload are the little-endian
; destination address. All subsequent payload bytes go to that address.
;
; Protocol: XMODEM/CRC, 128-byte data blocks, single-byte ACK/NAK.
; The original polling timeouts are approximate and there is no
; checksum-mode fallback. Original delay loops were calibrated at
; 1 MHz; the current SBC runs at 1.8432 MHz. Existing behavior is
; intentionally retained.
;
; RAM: $48-$4F (XMODEM workspace), $0300-$0383 (132-byte buffer).
;      The $0300 buffer is shared with the monitor line input.
; External services: ACIA_WriteChar, ACIA_TryReadChar.
;
; For ROM-equivalence testing, do not change the CRC table contents,
; instruction sequence, literal strings, or existing RAM addresses.
;----------------------------------------------------------------------

;----------------------------------------------------------------------
; XMODEM workspace in zero page
;----------------------------------------------------------------------

XMODEM_CRC_LO          = $48       ; Running CRC, low byte
XMODEM_CRC_HI          = $49       ; Running CRC, high byte
XMODEM_DEST_PTR        = $4A       ; Destination pointer, low byte
XMODEM_DEST_PTR_HI     = $4B       ; Destination pointer, high byte
XMODEM_BLOCK_NUM       = $4C       ; Expected block number
XMODEM_RETRY_LO        = $4D       ; Polling delay counter, low byte
XMODEM_RETRY_HI        = $4E       ; Polling delay counter, high byte
XMODEM_FIRST_BLOCK     = $4F       ; First block address flag

XMODEM_RX_BUFFER       = $0300     ; 132-byte XMODEM block buffer

;----------------------------------------------------------------------
; Protocol control codes
;----------------------------------------------------------------------

XMODEM_SOH             = $01
XMODEM_EOT             = $04
XMODEM_ACK             = $06
XMODEM_NAK             = $15
XMODEM_CAN             = $18       ; Defined for compatibility; unused
XMODEM_CR              = $0D
XMODEM_LF              = $0A
XMODEM_ESC             = $1B

;----------------------------------------------------------------------
; CRC-16/CCITT lookup tables
;
; Both 256-byte tables are intentionally retained in their original
; ROM positions. They precede executable code in the ROM image.
;
; Optional RAM-table build (NOT enabled in this ROM configuration):
;   1. Omit the two .BYTE table definitions below.
;   2. Replace their labels with writable, nonoverlapping RAM addresses,
;      for example $7D00 for LO and $7E00 for HI (256 bytes each).
;   3. Uncomment XMODEM_GenerateCRCTables and its JSR at the start of
;      XMODEM_Receive. The generator initializes all 512 bytes.
;   4. Reserve that RAM against uploaded programs: overwriting a table
;      during XMODEM reception would corrupt subsequent CRC checks.
;----------------------------------------------------------------------

XMODEM_CRC_TABLE_LO:
        .BYTE $00,$21,$42,$63,$84,$A5,$C6,$E7,$08,$29,$4A,$6B,$8C,$AD,$CE,$EF
        .BYTE $31,$10,$73,$52,$B5,$94,$F7,$D6,$39,$18,$7B,$5A,$BD,$9C,$FF,$DE
        .BYTE $62,$43,$20,$01,$E6,$C7,$A4,$85,$6A,$4B,$28,$09,$EE,$CF,$AC,$8D
        .BYTE $53,$72,$11,$30,$D7,$F6,$95,$B4,$5B,$7A,$19,$38,$DF,$FE,$9D,$BC
        .BYTE $C4,$E5,$86,$A7,$40,$61,$02,$23,$CC,$ED,$8E,$AF,$48,$69,$0A,$2B
        .BYTE $F5,$D4,$B7,$96,$71,$50,$33,$12,$FD,$DC,$BF,$9E,$79,$58,$3B,$1A
        .BYTE $A6,$87,$E4,$C5,$22,$03,$60,$41,$AE,$8F,$EC,$CD,$2A,$0B,$68,$49
        .BYTE $97,$B6,$D5,$F4,$13,$32,$51,$70,$9F,$BE,$DD,$FC,$1B,$3A,$59,$78
        .BYTE $88,$A9,$CA,$EB,$0C,$2D,$4E,$6F,$80,$A1,$C2,$E3,$04,$25,$46,$67
        .BYTE $B9,$98,$FB,$DA,$3D,$1C,$7F,$5E,$B1,$90,$F3,$D2,$35,$14,$77,$56
        .BYTE $EA,$CB,$A8,$89,$6E,$4F,$2C,$0D,$E2,$C3,$A0,$81,$66,$47,$24,$05
        .BYTE $DB,$FA,$99,$B8,$5F,$7E,$1D,$3C,$D3,$F2,$91,$B0,$57,$76,$15,$34
        .BYTE $4C,$6D,$0E,$2F,$C8,$E9,$8A,$AB,$44,$65,$06,$27,$C0,$E1,$82,$A3
        .BYTE $7D,$5C,$3F,$1E,$F9,$D8,$BB,$9A,$75,$54,$37,$16,$F1,$D0,$B3,$92
        .BYTE $2E,$0F,$6C,$4D,$AA,$8B,$E8,$C9,$26,$07,$64,$45,$A2,$83,$E0,$C1
        .BYTE $1F,$3E,$5D,$7C,$9B,$BA,$D9,$F8,$17,$36,$55,$74,$93,$B2,$D1,$F0

XMODEM_CRC_TABLE_HI:
        .BYTE $00,$10,$20,$30,$40,$50,$60,$70,$81,$91,$A1,$B1,$C1,$D1,$E1,$F1
        .BYTE $12,$02,$32,$22,$52,$42,$72,$62,$93,$83,$B3,$A3,$D3,$C3,$F3,$E3
        .BYTE $24,$34,$04,$14,$64,$74,$44,$54,$A5,$B5,$85,$95,$E5,$F5,$C5,$D5
        .BYTE $36,$26,$16,$06,$76,$66,$56,$46,$B7,$A7,$97,$87,$F7,$E7,$D7,$C7
        .BYTE $48,$58,$68,$78,$08,$18,$28,$38,$C9,$D9,$E9,$F9,$89,$99,$A9,$B9
        .BYTE $5A,$4A,$7A,$6A,$1A,$0A,$3A,$2A,$DB,$CB,$FB,$EB,$9B,$8B,$BB,$AB
        .BYTE $6C,$7C,$4C,$5C,$2C,$3C,$0C,$1C,$ED,$FD,$CD,$DD,$AD,$BD,$8D,$9D
        .BYTE $7E,$6E,$5E,$4E,$3E,$2E,$1E,$0E,$FF,$EF,$DF,$CF,$BF,$AF,$9F,$8F
        .BYTE $91,$81,$B1,$A1,$D1,$C1,$F1,$E1,$10,$00,$30,$20,$50,$40,$70,$60
        .BYTE $83,$93,$A3,$B3,$C3,$D3,$E3,$F3,$02,$12,$22,$32,$42,$52,$62,$72
        .BYTE $B5,$A5,$95,$85,$F5,$E5,$D5,$C5,$34,$24,$14,$04,$74,$64,$54,$44
        .BYTE $A7,$B7,$87,$97,$E7,$F7,$C7,$D7,$26,$36,$06,$16,$66,$76,$46,$56
        .BYTE $D9,$C9,$F9,$E9,$99,$89,$B9,$A9,$58,$48,$78,$68,$18,$08,$38,$28
        .BYTE $CB,$DB,$EB,$FB,$8B,$9B,$AB,$BB,$4A,$5A,$6A,$7A,$0A,$1A,$2A,$3A
        .BYTE $FD,$ED,$DD,$CD,$BD,$AD,$9D,$8D,$7C,$6C,$5C,$4C,$3C,$2C,$1C,$0C
        .BYTE $EF,$FF,$CF,$DF,$AF,$BF,$8F,$9F,$6E,$7E,$4E,$5E,$2E,$3E,$0E,$1E

;----------------------------------------------------------------------
; XMODEM_Receive
;
; Receive an .o64 program into RAM using XMODEM/CRC.
;
; Input:     None; uses ACIA serial interface
; Returns:   RTS on completion, ESC, or unrecoverable block mismatch
; Preserves: None guaranteed
; Blocking:  Yes; waits for sender with polling timeouts
; Notes:     Start address is embedded in the first data block.
;----------------------------------------------------------------------

XMODEM_Receive:
        ; Optional: build the CRC lookup tables in RAM at startup.
        ; Only enable after relocating both CRC tables to writable RAM
        ; and removing their precomputed .BYTE data from this module.
        ;JSR     XMODEM_GenerateCRCTables

        JSR     XMODEM_PrintPrompt
        LDA     #$01
        STA     XMODEM_BLOCK_NUM
        STA     XMODEM_FIRST_BLOCK

XMODEM_SendCRCRequest:
        LDA     #"C"
        JSR     ACIA_WriteChar
        LDA     #$FF
        STA     XMODEM_RETRY_HI
        LDA     #$00
        STA     XMODEM_CRC_LO
        STA     XMODEM_CRC_HI
        JSR     XMODEM_GetByte
        BCS     XMODEM_CheckControl
        BCC     XMODEM_SendCRCRequest

XMODEM_StartBlock:
        LDA     #$FF
        STA     XMODEM_RETRY_HI
        LDA     #$00
        STA     XMODEM_CRC_LO
        STA     XMODEM_CRC_HI
        JSR     XMODEM_GetByte
        BCC     XMODEM_StartBlock

XMODEM_CheckControl:
        CMP     #XMODEM_ESC
        BNE     XMODEM_CheckHeader
        RTS                             ; User cancelled transfer

XMODEM_CheckHeader:
        CMP     #XMODEM_SOH
        BEQ     XMODEM_ReadBlock
        CMP     #XMODEM_EOT
        BNE     XMODEM_BadCRC
        JMP     XMODEM_Done

XMODEM_ReadBlock:
        LDX     #$00

XMODEM_ReadNextByte:
        LDA     #$FF
        STA     XMODEM_RETRY_HI

XMODEM_WaitBlockByte:
        JSR     XMODEM_GetByte
        BCC     XMODEM_BadCRC

XMODEM_SaveBlockByte:
        STA     XMODEM_RX_BUFFER,X
        INX
        CPX     #$84                    ; 2 header + 128 data + 2 CRC
        BNE     XMODEM_ReadNextByte
        LDX     #$00
        LDA     XMODEM_RX_BUFFER,X
        CMP     XMODEM_BLOCK_NUM
        BEQ     XMODEM_CheckBlockComplement
        JSR     XMODEM_PrintError
        JSR     XMODEM_Flush
        RTS                             ; Unexpected block number

XMODEM_CheckBlockComplement:
        EOR     #$FF
        INX
        CMP     XMODEM_RX_BUFFER,X
        BEQ     XMODEM_VerifyCRC
        JSR     XMODEM_PrintError
        JSR     XMODEM_Flush
        RTS                             ; Invalid block-number complement

XMODEM_VerifyCRC:
        LDY     #$02

XMODEM_CalcCRC:
        LDA     XMODEM_RX_BUFFER,Y
        JSR     XMODEM_UpdateCRC
        INY
        CPY     #$82                    ; 128 payload bytes
        BNE     XMODEM_CalcCRC
        LDA     XMODEM_RX_BUFFER,Y
        CMP     XMODEM_CRC_HI
        BNE     XMODEM_BadCRC
        INY
        LDA     XMODEM_RX_BUFFER,Y
        CMP     XMODEM_CRC_LO
        BEQ     XMODEM_GoodCRC

XMODEM_BadCRC:
        JSR     XMODEM_Flush
        LDA     #XMODEM_NAK
        JSR     ACIA_WriteChar
        JMP     XMODEM_StartBlock

XMODEM_GoodCRC:
        LDX     #$02
        LDA     XMODEM_BLOCK_NUM
        CMP     #$01
        BNE     XMODEM_CopyBlock
        LDA     XMODEM_FIRST_BLOCK
        BEQ     XMODEM_CopyBlock
        LDA     XMODEM_RX_BUFFER,X
        STA     XMODEM_DEST_PTR
        INX
        LDA     XMODEM_RX_BUFFER,X
        STA     XMODEM_DEST_PTR+1
        INX
        DEC     XMODEM_FIRST_BLOCK

XMODEM_CopyBlock:
        LDY     #$00

XMODEM_CopyNextByte:
        LDA     XMODEM_RX_BUFFER,X
        STA     (XMODEM_DEST_PTR),Y
        INC     XMODEM_DEST_PTR
        BNE     XMODEM_CopyAdvance
        INC     XMODEM_DEST_PTR+1

XMODEM_CopyAdvance:
        INX
        CPX     #$82
        BNE     XMODEM_CopyNextByte

XMODEM_AckBlock:
        INC     XMODEM_BLOCK_NUM
        LDA     #XMODEM_ACK
        JSR     ACIA_WriteChar
        JMP     XMODEM_StartBlock

XMODEM_Done:
        LDA     #XMODEM_ACK
        JSR     ACIA_WriteChar
        JSR     XMODEM_Flush
        JSR     XMODEM_PrintSuccess
        RTS

;----------------------------------------------------------------------
; XMODEM_GetByte
;
; Poll ACIA for a received byte until available or timed out.
;
; Returns:   C=1: A holds received byte
;            C=0: no byte before polling timeout
; Clobbers:  A, processor flags
; Preserves: X, Y (via ACIA_TryReadChar)
; Notes:     Timeout counters are approximate, not a real-time clock.
;----------------------------------------------------------------------

XMODEM_GetByte:
        LDA     #$00
        STA     XMODEM_RETRY_LO

XMODEM_PollInput:
        JSR     ACIA_TryReadChar
        BCS     XMODEM_ByteReady
        DEC     XMODEM_RETRY_LO
        BNE     XMODEM_PollInput
        DEC     XMODEM_RETRY_HI
        BNE     XMODEM_PollInput
        CLC

XMODEM_ByteReady:
        RTS

;----------------------------------------------------------------------
; XMODEM_Flush
;
; Discard input until a quiet interval occurs.
;----------------------------------------------------------------------

XMODEM_Flush:
        LDA     #$70
        STA     XMODEM_RETRY_HI

XMODEM_FlushNext:
        JSR     XMODEM_GetByte
        BCS     XMODEM_Flush
        RTS

;----------------------------------------------------------------------
; Short serial messages
;----------------------------------------------------------------------

XMODEM_PrintPrompt:
        LDX     #$00

XMODEM_PromptNext:
        LDA     XMODEM_PROMPT_TEXT,X
        BEQ     XMODEM_PromptExit
        JSR     ACIA_WriteChar
        INX
        BNE     XMODEM_PromptNext

XMODEM_PromptExit:
        RTS

XMODEM_PROMPT_TEXT:
        .BYTE   "X/CRC. <Esc> to quit."
        .BYTE   XMODEM_CR, XMODEM_LF
        .BYTE   0

XMODEM_PrintError:
        LDX     #$00

XMODEM_ErrorNext:
        LDA     XMODEM_ERROR_TEXT,X
        BEQ     XMODEM_ErrorExit
        JSR     ACIA_WriteChar
        INX
        BNE     XMODEM_ErrorNext

XMODEM_ErrorExit:
        RTS

XMODEM_ERROR_TEXT:
        .BYTE   "Upl Err!"
        .BYTE   XMODEM_CR, XMODEM_LF
        .BYTE   0

XMODEM_PrintSuccess:
        LDX     #$00

XMODEM_SuccessNext:
        LDA     XMODEM_SUCCESS_TEXT,X
        BEQ     XMODEM_SuccessExit
        JSR     ACIA_WriteChar
        INX
        BNE     XMODEM_SuccessNext

XMODEM_SuccessExit:
        RTS

XMODEM_SUCCESS_TEXT:
        .BYTE   "Upl OK!"
        .BYTE   XMODEM_CR, XMODEM_LF
        .BYTE   0

;----------------------------------------------------------------------
; XMODEM_UpdateCRC
;
; Update the 16-bit running CRC using the precomputed lookup tables.
;
; Input:     A = next payload byte
; Clobbers:  A, X, processor flags
;----------------------------------------------------------------------

XMODEM_UpdateCRC:
        EOR     XMODEM_CRC_LO+1
        TAX
        LDA     XMODEM_CRC_LO
        EOR     XMODEM_CRC_TABLE_HI,X
        STA     XMODEM_CRC_LO+1
        LDA     XMODEM_CRC_TABLE_LO,X
        STA     XMODEM_CRC_LO
        RTS

;----------------------------------------------------------------------
; XMODEM_GenerateCRCTables (optional RAM-only implementation)
;
; Generate the two 256-byte CRC-16/CCITT lookup tables at runtime.
; The precomputed ROM tables above remain the default for this BIOS.
;
; Requires:
;   XMODEM_CRC_TABLE_LO and XMODEM_CRC_TABLE_HI must each reference
;   a separate, writable, 256-byte RAM region. They must not overlap
;   the monitor, XMODEM workspace, stack, or receiving program.
;
; Enable by uncommenting this routine and the JSR at XMODEM_Receive.
; Clobbers:  A, X, Y, processor flags
;----------------------------------------------------------------------
;
;XMODEM_GenerateCRCTables:
;        LDX     #$00
;        TXA                             ; Zero both CRC tables
;
;XMODEM_CRC_ZeroNext:
;        STA     XMODEM_CRC_TABLE_LO,X
;        STA     XMODEM_CRC_TABLE_HI,X
;        INX
;        BNE     XMODEM_CRC_ZeroNext
;
;        LDX     #$00
;
;XMODEM_CRC_GenerateNext:
;        TXA
;        EOR     XMODEM_CRC_TABLE_HI,X   ; Seed high byte with index
;        STA     XMODEM_CRC_TABLE_HI,X
;        LDY     #$08                    ; Eight CRC shifts per entry
;
;XMODEM_CRC_ShiftBit:
;        ASL     XMODEM_CRC_TABLE_LO,X
;        ROL     XMODEM_CRC_TABLE_HI,X
;        BCC     XMODEM_CRC_BitDone      ; No polynomial XOR
;
;        LDA     XMODEM_CRC_TABLE_HI,X
;        EOR     #$10                    ; CRC polynomial $1021
;        STA     XMODEM_CRC_TABLE_HI,X
;        LDA     XMODEM_CRC_TABLE_LO,X
;        EOR     #$21
;        STA     XMODEM_CRC_TABLE_LO,X
;
;XMODEM_CRC_BitDone:
;        DEY
;        BNE     XMODEM_CRC_ShiftBit
;        INX
;        BNE     XMODEM_CRC_GenerateNext
;        RTS
;
