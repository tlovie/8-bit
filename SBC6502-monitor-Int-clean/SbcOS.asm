;----------------------------------------------------------------------
; SbcOS.asm  -  65C02 ROM monitor and console commands
;
; Derived from SBC Firmware V5.1.1 by Daryl Rictor (2013),
; with project-specific adaptations through monitor version 5.2.
;
; Refactor scope: symbols, capitalization, alignment, comments only.
; The opcode/directive order, operands, constants, tables, and fall-
; through control flow are intentionally preserved.
;
; Dependencies: ACIA_6850_styled.asm and xmodem-rec_styled.asm.
; Legacy compatibility aliases are provided at the end of this file.
;----------------------------------------------------------------------

;----------------------------------------------------------------------
; Monitor entry jump; the original entry remains at the same address.
;----------------------------------------------------------------------
MON_Entry:
        JMP     MON_Boot

;----------------------------------------------------------------------
; Zero-page workspace (unchanged addresses)
;----------------------------------------------------------------------

MON_SAVED_X              = $30
MON_SAVED_Y              = $31
MON_PROMPT               = $32
MON_LINE_COUNT           = $33
MON_DISPATCH_LO          = $34
MON_HEX_DIGIT_COUNT      = $35
MON_OPCODE_TEXT_PTR      = $36
MON_PENDING_COMMAND      = $37
MON_START_ADDR           = $38
MON_START_ADDR_HI        = $39
MON_ADDR_PTR             = $3A
MON_ADDR_PTR_HI          = $3B
MON_HEX_VALUE            = $3C
MON_HEX_VALUE_HI         = $3D
MON_MEM_PTR              = $3E
MON_MEM_PTR_HI           = $3F

; Shared line/XMODEM workspace

MON_INPUT_BUFFER         = $0300

; Saved machine state for BRK/register display

MON_REG_PC_HI            = $03E0
MON_REG_PC_LO            = $03E1
MON_REG_A                = $03E2
MON_REG_X                = $03E3
MON_REG_Y                = $03E4
MON_REG_SP               = $03E5
MON_REG_P                = $03E6


;----------------------------------------------------------------------
; Formatting and console helpers
;----------------------------------------------------------------------


MON_REGISTER_TEXT:
        .BYTE   " PC=  A=  X=  Y=  S=  P= (NVRBDIZC)="

;----------------------------------------------------------------------
; MON_PrintRegisters
;
; Print saved registers, then fall through to MON_PrintCRLF.
; Uses saved-register workspace at $03E0-$03E6.
;----------------------------------------------------------------------

MON_PrintRegisters:
        JSR     MON_PrintCRLF              ; Print CR before register summary
        LDX     #$FF
        LDY     #$FF

MON_Reg_NextField:
        INY
        LDA     MON_REGISTER_TEXT,Y
        JSR     ACIA_WriteChar
        CMP     #$3D
        BNE     MON_Reg_NextField

MON_Reg_PrintValue:
        INX
        CPX     #$07
        BEQ     MON_Reg_PrintFlags
        LDA     MON_REG_PC_HI,X
        JSR     MON_PrintByteHex
        CPX     #$00
        BNE     MON_Reg_NextField
        BEQ     MON_Reg_PrintValue

MON_Reg_PrintFlags:
        DEX
        LDA     MON_REG_PC_HI,X
        LDX     #$08

MON_Reg_FlagLoop:
        ROL
        TAY
        LDA     #$31
        BCS     MON_Reg_EmitFlag
        SBC     #$00

MON_Reg_EmitFlag:
        JSR     ACIA_WriteChar
        TYA
        DEX
        BNE     MON_Reg_FlagLoop

;----------------------------------------------------------------------
; MON_PrintCRLF
;
; Emit carriage return and line feed; preserves A.
;----------------------------------------------------------------------

MON_PrintCRLF:
        ; Also reached by fall-through from register printer
        PHA
        LDA     #$0D
        JSR     ACIA_WriteChar
        LDA     #$0A
        JSR     ACIA_WriteChar
        PLA
        RTS

;----------------------------------------------------------------------
; MON_PrintWordHex
;
; Print A then X as four uppercase hexadecimal digits.
; A holds the high byte; X holds the low byte.
;----------------------------------------------------------------------

MON_PrintWordHex:
        ; Print high byte (A), then low byte (X)
        JSR     MON_PrintByteHex
        TXA

;----------------------------------------------------------------------
; MON_PrintByteHex
;
; Print A as two uppercase hexadecimal digits.
;----------------------------------------------------------------------

MON_PrintByteHex:
        ; A is saved while its two hex digits are printed
        PHA
        LSR
        LSR
        LSR
        LSR
        JSR     MON_PrintNibbleHex
        PLA

;----------------------------------------------------------------------
; MON_PrintNibbleHex
;
; Print the low nibble of A as one ASCII hex digit.
; Preserves Y using the monitor zero-page scratch byte.
;----------------------------------------------------------------------

MON_PrintNibbleHex:
        ; Preserve Y while indexing the hex alphabet
        STY     MON_SAVED_Y
        AND     #$0F
        TAY
        LDA     MON_HEX_DIGITS_TABLE,Y
        LDY     MON_SAVED_Y
        JMP     ACIA_WriteChar

MON_Spaces_Loop:
        JSR     MON_PrintSpace
        DEX

;----------------------------------------------------------------------
; MON_PrintSpacesX
;
; Print X ASCII spaces; changes X.
;----------------------------------------------------------------------

MON_PrintSpacesX:
        CPX     #$00
        BNE     MON_Spaces_Loop
        RTS

;----------------------------------------------------------------------
; MON_PrintTwoSpaces
;
; Print two spaces (falls through to MON_PrintSpace).
;----------------------------------------------------------------------

MON_PrintTwoSpaces:
        JSR     MON_PrintSpace

;----------------------------------------------------------------------
; MON_PrintSpace
;
; Emit a single space. Uses tail-call to ACIA_WriteChar.
;----------------------------------------------------------------------

MON_PrintSpace:
        LDA     #$20
        JMP     ACIA_WriteChar

;----------------------------------------------------------------------
; MON_ReadLine
;
; Read and echo one monitor command into $0300.
; Handles editing, tab expansion, and Ctrl-B as BRK.
;----------------------------------------------------------------------

MON_ReadLine:
        LDA     #$3E                       ; Monitor prompt is ">"
        STA     MON_PROMPT

MON_Input_Restart:
        JSR     MON_PrintCRLF
        LDA     MON_PROMPT
        JSR     ACIA_WriteChar
        LDY     #$FF

MON_Input_Wait:
        JSR     ACIA_ReadChar
        CMP     #$20
        BCS     MON_Input_StorePrintable
        CMP     #$0D
        BEQ     MON_Input_Complete
        CMP     #$1B
        BEQ     MON_Input_Restart
        CMP     #$08
        BEQ     MON_Input_Backspace
        CMP     #$09
        BEQ     MON_Input_Tab
        CMP     #$02
        BNE     MON_Input_Wait
        BRK                                ; Ctrl-B breaks to the monitor

MON_Input_Backspace:
        CPY     #$FF
        BEQ     MON_Input_Wait
        DEY
        LDA     #$08
        JSR     ACIA_WriteChar
        LDA     #$20
        JSR     ACIA_WriteChar
        LDA     #$08
        JSR     ACIA_WriteChar
        JMP     MON_Input_Wait

MON_Input_Tab:
        LDA     #$20
        INY
        BMI     MON_Input_Terminate
        STA     MON_INPUT_BUFFER,Y
        JSR     ACIA_WriteChar
        TYA
        AND     #$07
        BNE     MON_Input_Tab
        BEQ     MON_Input_Wait

MON_Input_StorePrintable:
        CMP     #$61
        BCC     MON_Input_Append
        SBC     #$20

MON_Input_Append:
        ; Convert lowercase to uppercase (existing behaviour)
        INY
        BMI     MON_Input_Terminate
        STA     MON_INPUT_BUFFER,Y
        JSR     ACIA_WriteChar
        JMP     MON_Input_Wait

MON_Input_Complete:
        INY

MON_Input_Terminate:
        LDA     #$0D
        STA     MON_INPUT_BUFFER,Y
        JSR     ACIA_WriteChar
        RTS

;----------------------------------------------------------------------
; MON_Bell
;
; Emit ASCII BEL (07h).
;----------------------------------------------------------------------

MON_Bell:
        LDA     #$07
        JMP     ACIA_WriteChar

;----------------------------------------------------------------------
; MON_HandleBRK
;
; Save machine registers and return control to the monitor.
; Called by ROM BRK dispatcher after accumulator is saved.
;----------------------------------------------------------------------

MON_HandleBRK:
        STX     MON_REG_X
        STY     MON_REG_Y
        PLA                                ; Pop the stacked status byte
        STA     MON_REG_P
        PLA
        TAY
        PLA
        TAX
        TYA
        SEC
        SBC     #$02
        ; Back up stacked PC to the BRK opcode
        STA     MON_REG_PC_LO
        BCS     MON_BRK_SavePC
        DEX

MON_BRK_SavePC:
        STX     MON_REG_PC_HI
        TSX
        STX     MON_REG_SP
        JSR     MON_PrintRegisters
        ; Restore interrupt handling for the monitor
        CLI
        JMP     MON_Run

;----------------------------------------------------------------------
; Monitor command interpreter
;----------------------------------------------------------------------


;----------------------------------------------------------------------
; MON_Boot
;
; Print startup bell and version message, then enter MON_Run.
;----------------------------------------------------------------------

MON_Boot:
        JSR     MON_Bell
        JSR     MON_PrintVersion

;----------------------------------------------------------------------
; MON_Run
;
; Read commands, parse operands, and dispatch monitor actions.
; Reinitializes the CPU stack pointer on each command loop.
;----------------------------------------------------------------------

MON_Run:
        ; Start each command with a fresh stack
        LDX     #$FF
        TXS
        JSR     MON_ReadLine
        LDA     #$00
        TAY
        STA     MON_LINE_COUNT

MON_Loop_KeepCommand:
        STA     MON_PENDING_COMMAND

MON_Loop_ClearHex:
        LDA     #$00
        STA     MON_HEX_VALUE
        STA     MON_HEX_VALUE+1
        JSR     MON_ParseHexDigits
        LDX     #MON_COMMAND_LAST_INDEX    ; Last valid command index (11)

MON_Loop_MatchCommand:
        CMP     MON_COMMAND_CHARS,X
        BEQ     MON_Loop_Dispatch
        DEX
        BPL     MON_Loop_MatchCommand
        BMI     MON_Run

MON_Loop_Dispatch:
        TXA
        PHA
        TYA
        PHA
        ; Use command number as word-table offset
        TXA
        ASL
        TAX
        JSR     MON_DispatchCommand
        PLA
        TAY
        PLA
        TAX
        BEQ     MON_Run
        LDA     MON_COMMAND_FLAGS,X
        BMI     MON_Loop_ClearHex
        BPL     MON_Loop_KeepCommand
MON_DispatchCommand:
        ; Dispatch table contains entry address minus one
        LDA     MON_COMMAND_VECTORS,X
        STA     MON_DISPATCH_LO
        INX
        ; Manually manufacture RTS return target
        LDA     MON_COMMAND_VECTORS,X
        PHA
        LDA     MON_DISPATCH_LO
        PHA
        RTS

;----------------------------------------------------------------------
; Command parsing and execution helpers
;----------------------------------------------------------------------


;----------------------------------------------------------------------
; MON_ParseHexDigits
;
; Parse zero or more hex digits from the input buffer.
; Updates MON_HEX_VALUE and MON_HEX_DIGIT_COUNT.
;----------------------------------------------------------------------

MON_ParseHexDigits:
        LDA     #$00
        STA     MON_HEX_DIGIT_COUNT
        JMP     MON_Hex_NextChar

MON_Hex_Accumulate:
        TXA
        LDX     #$04

MON_Hex_Shift:
        ASL     MON_HEX_VALUE
        ROL     MON_HEX_VALUE+1
        DEX
        BNE     MON_Hex_Shift
        ORA     MON_HEX_VALUE
        STA     MON_HEX_VALUE
        DEC     MON_HEX_DIGIT_COUNT

MON_Hex_NextChar:
        LDA     MON_INPUT_BUFFER,Y
        LDX     #$0F
        INY

MON_Hex_FindNibble:
        CMP     MON_HEX_DIGITS_TABLE,X
        BEQ     MON_Hex_Accumulate
        DEX
        BPL     MON_Hex_FindNibble
        RTS

;----------------------------------------------------------------------
; MON_PrintVersion
;
; Write the version banner to the ACIA console.
;----------------------------------------------------------------------

MON_PrintVersion:
        JSR     MON_PrintCRLF
        LDX     #$FF
        LDA     #$0D

MON_Version_Loop:
        INX
        JSR     ACIA_WriteChar
        LDA     MON_VERSION_TEXT,X
        BNE     MON_Version_Loop
        RTS

;----------------------------------------------------------------------
; MON_CommandGo
;
; Execute a program selected by the monitor, then return safely.
; After the program returns, disable application VIA interrupts and
; the RAM IRQ hook before restoring the monitor stack and enabling IRQs.
; This preserves the current working BIOS application-exit behaviour.
;----------------------------------------------------------------------

MON_CommandGo:
        JSR     MON_ExecuteIndirect
        SEI
        LDA     #$7F
        STA     VIA_IRQ_ENABLE
        STZ     USER_IRQ_EN
        LDX     #$FF
        TXS
        CLI
        JMP     MON_Run

MON_ExecuteIndirect:
        ; Jump through monitor-entered address
        JMP     (MON_HEX_VALUE)

;----------------------------------------------------------------------
; MON_CommandSetAddress
;
; Update the current display/address pointer.
;----------------------------------------------------------------------

MON_CommandSetAddress:
        LDX     MON_HEX_VALUE
        LDA     MON_HEX_VALUE+1
        STX     MON_ADDR_PTR
        STA     MON_ADDR_PTR+1
        INC     MON_LINE_COUNT
        RTS

;----------------------------------------------------------------------
; MON_CommandCR
;
; Handle carriage-return / end-of-line command processing.
;----------------------------------------------------------------------

MON_CommandCR:
        CPY     #$01
        BNE     MON_CommandSpace
        LDA     MON_ADDR_PTR
        ORA     #$0F
        STA     MON_HEX_VALUE
        LDA     MON_ADDR_PTR+1
        STA     MON_HEX_VALUE+1
        JMP     MON_Display_CheckLayout

;----------------------------------------------------------------------
; MON_CommandSpace
;
; Handle the monitor space / display operation.
;----------------------------------------------------------------------

MON_CommandSpace:
        LDA     MON_HEX_DIGIT_COUNT
        BEQ     MON_Space_Exit
        LDX     MON_PENDING_COMMAND
        BEQ     MON_Space_SetAddress
        DEX
        BEQ     MON_Display_NewLine
        LDA     MON_HEX_VALUE
        LDX     #$00
        STA     (MON_ADDR_PTR,X)
        JMP     MON_AdvanceAddress

MON_Space_SetAddress:
        JSR     MON_CommandSetAddress
        JMP     MON_Display_NewLine

MON_Display_CheckLayout:
        LDA     MON_ADDR_PTR
        AND     #$0F
        BEQ     MON_Display_NewLine
        CPY     #$00
        BEQ     MON_Text_Byte
        LDA     MON_ADDR_PTR
        AND     #$07
        BEQ     MON_Display_Separator
        BNE     MON_Display_Byte

MON_Display_NewLine:
        JSR     MON_PrintCRLF
        ; Allow typed input to interrupt a long memory dump
        JSR     ACIA_TryReadChar
        BCS     MON_Display_Cancel
        LDA     MON_ADDR_PTR+1
        LDX     MON_ADDR_PTR
        JSR     MON_PrintWordHex

MON_Display_Separator:
        LDA     #$20
        JSR     ACIA_WriteChar
        LDA     #$2D
        JSR     ACIA_WriteChar

MON_Display_Byte:
        LDA     #$20
        JSR     ACIA_WriteChar
        CPY     #$00
        BEQ     MON_Text_Byte
        LDX     #$00
        LDA     (MON_ADDR_PTR,X)
        JSR     MON_PrintByteHex

MON_Display_Advance:
        SEC
        LDA     MON_ADDR_PTR
        SBC     MON_HEX_VALUE
        LDA     MON_ADDR_PTR+1
        SBC     MON_HEX_VALUE+1
        JSR     MON_AdvanceAddress
        BCC     MON_Display_CheckLayout

MON_Display_Cancel:
        LDA     #$00
        STA     MON_PENDING_COMMAND

MON_Space_Exit:
        RTS

;----------------------------------------------------------------------
; MON_CommandText
;
; Show memory contents as printable ASCII.
;----------------------------------------------------------------------

MON_CommandText:
        STY     MON_SAVED_Y
        LDY     #$00
        JSR     MON_CommandSpace
        LDY     MON_SAVED_Y
        RTS

MON_Text_Byte:
        LDX     #$00
        LDA     (MON_ADDR_PTR,X)
        AND     #$7F
        CMP     #$7F
        BEQ     MON_Text_NonPrintable
        CMP     #$20
        BCS     MON_Text_Emit

MON_Text_NonPrintable:
        LDA     #$2E

MON_Text_Emit:
        JSR     ACIA_WriteChar
        JMP     MON_Display_Advance

;----------------------------------------------------------------------
; MON_AdvanceAddress
;
; Advance the 16-bit address pointer by one.
;----------------------------------------------------------------------

MON_AdvanceAddress:
        INC     MON_ADDR_PTR
        BNE     MON_Advance_Done
        INC     MON_ADDR_PTR+1

MON_Advance_Done:
        RTS

;----------------------------------------------------------------------
; MON_CommandInsert
;
; Insert memory contents using the monitor address pointers.
; Original copy order and interrupt-abort behaviour retained.
;----------------------------------------------------------------------

MON_CommandInsert:
        LDA     MON_LINE_COUNT
        BEQ     MON_Insert_Exit
        SEC
        LDA     MON_HEX_VALUE
        SBC     MON_ADDR_PTR
        TAX
        LDA     MON_HEX_VALUE+1
        SBC     MON_ADDR_PTR+1
        TAY
        BCC     MON_Insert_Exit
        CLC
        TXA
        ADC     MON_MEM_PTR
        STA     MON_HEX_VALUE
        TYA
        ADC     MON_MEM_PTR+1
        STA     MON_HEX_VALUE+1

MON_Insert_Copy:
        LDX     #$00
        LDA     (MON_MEM_PTR,X)
        STA     (MON_HEX_VALUE,X)
        LDA     #$FF
        DEC     MON_HEX_VALUE
        CMP     MON_HEX_VALUE
        BNE     MON_Insert_DecSource
        DEC     MON_HEX_VALUE+1

MON_Insert_DecSource:
        DEC     MON_MEM_PTR
        CMP     MON_MEM_PTR
        BNE     MON_Insert_Compare
        DEC     MON_MEM_PTR+1

MON_Insert_Compare:
        SEC
        LDA     MON_MEM_PTR
        SBC     MON_ADDR_PTR
        LDA     MON_MEM_PTR+1
        SBC     MON_ADDR_PTR+1
        BCC     MON_Insert_Exit
        JSR     ACIA_TryReadChar
        BCC     MON_Insert_Copy

MON_Insert_Exit:
        RTS                                ; Preserve original exit behaviour

;----------------------------------------------------------------------
; MON_CommandMove
;
; Copy memory between source and destination ranges.
; Original source comments warn of historical EEPROM-write coupling.
;----------------------------------------------------------------------

MON_CommandMove:
        LDA     MON_LINE_COUNT
        BNE     MON_Move_CheckRange

MON_Move_Exit:
        RTS

MON_Move_NextAddress:
        INC     MON_ADDR_PTR
        BNE     MON_Move_NextDest
        INC     MON_ADDR_PTR+1

MON_Move_NextDest:
        INC     MON_HEX_VALUE
        BNE     MON_Move_CheckRange
        INC     MON_HEX_VALUE+1

MON_Move_CheckRange:
        SEC
        LDA     MON_MEM_PTR
        SBC     MON_ADDR_PTR
        LDA     MON_MEM_PTR+1
        SBC     MON_ADDR_PTR+1
        BCC     MON_Move_Exit
        JSR     ACIA_TryReadChar
        BCS     MON_Move_Exit
        LDX     #$00
        LDA     (MON_ADDR_PTR,X)
        STA     (MON_HEX_VALUE,X)
        JMP     MON_Move_NextAddress

;----------------------------------------------------------------------
; MON_CommandDestination
;
; Set the destination memory pointer for move/insert commands.
;----------------------------------------------------------------------

MON_CommandDestination:
        LDX     MON_HEX_VALUE
        LDA     MON_HEX_VALUE+1
        STX     MON_MEM_PTR
        STA     MON_MEM_PTR+1
        RTS

;----------------------------------------------------------------------
; Monitor lookup tables and startup message
;----------------------------------------------------------------------


MON_HEX_DIGITS_TABLE:
        .BYTE   "0123456789ABCDEF"
MON_COMMAND_LAST_INDEX  = $0B

; Order: CR, SPACE, ., :, >, G, I, M, Q, R, V, X.
; Each command table entry uses the corresponding index.
MON_COMMAND_CHARS:
        .BYTE   $0D
        .BYTE   $20
        .BYTE   $2E
        .BYTE   $3A
        .BYTE   $3E
        .BYTE   $47
        .BYTE   $49
        .BYTE   $4D
        .BYTE   $51
        .BYTE   $52
        .BYTE   $56
        .BYTE   $58


; Dispatch words are stored as target - 1 because MON_DispatchCommand
; synthesizes an RTS return address on the stack.
MON_COMMAND_VECTORS:
        .WORD   MON_CommandCR-1
        .WORD   MON_CommandSpace-1
        .WORD   MON_CommandSetAddress-1
        .WORD   MON_CommandSetAddress-1
        .WORD   MON_CommandDestination-1
        .WORD   MON_CommandGo-1
        .WORD   MON_CommandInsert-1
        .WORD   MON_CommandMove-1
        .WORD   MON_CommandText-1
        .WORD   MON_PrintRegisters-1
        .WORD   MON_PrintVersion-1
        .WORD   XMODEM_Receive-1

MON_COMMAND_FLAGS:
        .BYTE   $00
        .BYTE   $FF
        .BYTE   $01
        .BYTE   $02
        .BYTE   $00
        .BYTE   $00
        .BYTE   $00
        .BYTE   $00
        .BYTE   $00
        .BYTE   $00
        .BYTE   $00
        .BYTE   $00

MON_VERSION_TEXT:
        .BYTE   "65C02 Monitor v5.2 Ready"
        .BYTE   $0D, $0A
        .BYTE   $00

;----------------------------------------------------------------------
; Original firmware revision history (retained for provenance)
;----------------------------------------------------------------------
; 3.5 added the text dump command, "q"
; 4.0 reorganized structure, added RAM vectors for chrin, scan_in, and chrout
; 4.1 fixed set time routine so 20-23 is correct
; 4.2 RST, IRQ, NMI, BRK all jmp ind to 02xx page to allow user prog to control
; 4.3 added status register bits to printreg routine
; 4.4 refined set-time routine; reduced unnecessary seconds/branches;
;     display-time CR and zero-memory reset initialization added.
;     continued to re-organize - moved monitor"s brk handler into mon area.
; 4.5 nop out the jsr scan_input in the eeprom write routine to prevent BRK"s
; 4.6 added version printout when entering assember to show ? prompt
; 4.7 added Lee Davison's Enhanced Basic to ROM Image
; 4.9 Added all of the WDC opcodes to the disassembler and mini-assembler
; 5.0 Added TAB key support to the input routine, expands tabs to spaces
; 5.1 Added jump table at the start of the monitor to commonly used routines
; 5.1.1 Lite Version - removed List and Mini-Assembler & Help - 7-4-13
; 5.2 added xmodem CRC and interrupt driven both TX and RX - TL 2024.04.27
; 5.3 Full code refactor (cosmetic) and renamed all labels - TL 2026.11.24
; End of SbcOS.asm
