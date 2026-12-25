; CS-226 Assignment 4 — Smart Utility Bill & Load-Shedding Telemetry Analyzer
; MASM 32-bit / Irvine32 reference implementation core.
; Build in a 32-bit Visual Studio MASM project with Irvine32 installed.
; Note: ReadFloat returns the entered value in ST(0); WriteFloat displays ST(0).
; The code keeps the energy array REAL8 and telemetry array BYTE as required.

INCLUDE Irvine32.inc

MAX_HOURS EQU 24

.data
; Example 24-hour dataset. Values are kWh; status bits:
; bit0 grid, bit1 surge, bit2 brownout, bits3..7 fault code.
consumptionArr REAL8 1.25,0.80,0.65,1.10,1.40,2.10,2.40,1.75,1.30,0.95,1.15,1.60,2.00,2.25,1.80,1.55,1.35,1.10,0.90,1.25,1.45,1.70,1.20,0.85
statusArr BYTE 01h,00h,03h,01h,05h,01h,09h,00h,11h,01h,21h,03h,01h,53h,05h,01h,00h,19h,01h,07h,00h,01h,31h,00h

tenVal REAL8 10.0
fifteenVal REAL8 15.0
twentyFiveVal REAL8 25.0
rate1 REAL8 22.50
rate2 REAL8 35.75
rate3 REAL8 48.20
taxFactor REAL8 1.17
threeVal REAL8 3.0
zeroVal REAL8 0.0

totalGrid REAL8 0.0
totalBackup REAL8 0.0
baseCost REAL8 0.0
finalBill REAL8 0.0
peakAverage REAL8 0.0
windowSum REAL8 0.0
remainingKWh REAL8 0.0
slabAmount REAL8 0.0

loadShedding DWORD 0
surgeCount DWORD 0
brownoutCount DWORD 0
glitchCount DWORD 0
highestFault DWORD 0
highestFaultHour DWORD 0
peakStart DWORD 0
hourIndex DWORD 0
inputChoice DWORD 1

msgTitle BYTE "SMART UTILITY BILL & LOAD-SHEDDING TELEMETRY ANALYZER",0
msgMode BYTE 0Dh,0Ah,"1. Preconfigured dataset",0Dh,0Ah,
             "2. Manually enter 24 hourly kWh readings",0Dh,0Ah,
             "Select mode: ",0
msgHour BYTE "Enter kWh for hour ",0
msgColon BYTE ": ",0
msgGrid BYTE 0Dh,0Ah,"Grid energy (kWh): ",0
msgBackup BYTE 0Dh,0Ah,"Backup energy (kWh): ",0
msgBase BYTE 0Dh,0Ah,"Base tariff (Rs.): ",0
msgFinal BYTE 0Dh,0Ah,"Final bill with 17% surcharge (Rs.): ",0
msgLoad BYTE 0Dh,0Ah,"Load-shedding hours: ",0
msgSurge BYTE 0Dh,0Ah,"Voltage surge events: ",0
msgBrown BYTE 0Dh,0Ah,"Brownout events: ",0
msgGlitch BYTE 0Dh,0Ah,"Sensor glitches: ",0
msgFault BYTE 0Dh,0Ah,"Highest fault code: ",0
msgFaultHour BYTE " at hour: ",0
msgPeak BYTE 0Dh,0Ah,"Peak 3-hour window starts at hour: ",0
msgPeakAvg BYTE 0Dh,0Ah,"Peak 3-hour average (kWh): ",0
msgCritical BYTE 0Dh,0Ah,"CRITICAL: SURGE OR SENSOR GLITCH DETECTED!",0
msgOptimal BYTE 0Dh,0Ah,"OPTIMAL GRID STATUS: NO SURGE/GLITCH EVENTS.",0
msgDone BYTE 0Dh,0Ah,"Analysis complete.",0

.code
main PROC
    call Clrscr
    mov edx, OFFSET msgTitle
    call WriteString
    mov edx, OFFSET msgMode
    call WriteString
    call ReadInt
    mov inputChoice, eax
    cmp eax, 2
    jne DoAnalysis
    call ManualInput

DoAnalysis:
    call AnalyzeDay
    call CalculateBill
    call FindPeakCall
    call DisplayReport
    call WaitMsg
    exit
main ENDP

; Manual mode overrides hourly energy readings. Telemetry bytes remain the
; configured meter-status dataset; this keeps both arrays aligned by hour.
ManualInput PROC USES esi
    mov esi, 0
ManualLoop:
    cmp esi, MAX_HOURS
    jae ManualDone
    mov edx, OFFSET msgHour
    call WriteString
    mov eax, esi
    call WriteDec
    mov edx, OFFSET msgColon
    call WriteString
    call ReadFloat
    fstp REAL8 PTR consumptionArr[esi*8]
    inc esi
    jmp ManualLoop
ManualDone:
    ret
ManualInput ENDP

; Scan all 24 status bytes and filter energy by grid/backup flag.
AnalyzeDay PROC USES esi eax ebx
    finit
    fldz
    fstp totalGrid
    fldz
    fstp totalBackup
    mov loadShedding, 0
    mov surgeCount, 0
    mov brownoutCount, 0
    mov glitchCount, 0
    mov highestFault, 0
    mov highestFaultHour, 0
    mov esi, 0
ScanLoop:
    cmp esi, MAX_HOURS
    jae ScanDone
    mov al, statusArr[esi]
    test al, 01h
    jz BackupHour
    fld totalGrid
    fadd REAL8 PTR consumptionArr[esi*8]
    fstp totalGrid
    jmp CheckFlags
BackupHour:
    inc loadShedding
    fld totalBackup
    fadd REAL8 PTR consumptionArr[esi*8]
    fstp totalBackup

CheckFlags:
    mov al, statusArr[esi]
    test al, 02h
    jz CheckBrown
    inc surgeCount
CheckBrown:
    test al, 04h
    jz CheckGlitch
    inc brownoutCount
CheckGlitch:
    mov al, statusArr[esi]
    and al, 06h
    cmp al, 06h
    jne ExtractFault
    inc glitchCount

ExtractFault:
    movzx eax, statusArr[esi]
    shr eax, 3
    cmp eax, highestFault
    jbe NextHour
    mov highestFault, eax
    mov highestFaultHour, esi
NextHour:
    inc esi
    jmp ScanLoop
ScanDone:
    ret
AnalyzeDay ENDP

; Progressive slab billing using x87 floating-point arithmetic.
; Base = min(G,10)*22.50 + min(max(G-10,0),15)*35.75
;       + max(G-25,0)*48.20; final = base*1.17.
CalculateBill PROC
    finit
    fldz
    fstp baseCost

    ; Slab 1: if G >= 10 use 10, otherwise use G.
    fld totalGrid
    fcom REAL8 PTR tenVal
    fstsw ax
    sahf
    fstp st(0)
    jae Slab1Full
    ; G < 10
    fld totalGrid
    fmul REAL8 PTR rate1
    fstp baseCost
    jmp Slab2Start
Slab1Full:
    fld tenVal
    fmul REAL8 PTR rate1
    fstp baseCost

Slab2Start:
    ; Remaining = max(G - 10, 0)
    fld totalGrid
    fsub REAL8 PTR tenVal
    ftst
    fstsw ax
    sahf
    jbe NoSlab2
    ; If remaining > 15, charge 15; otherwise charge remaining.
    fld st(0)
    fcom REAL8 PTR fifteenVal
    fstsw ax
    sahf
    ja Slab2Cap
    ; remaining <= 15
    fmul REAL8 PTR rate2
    fld baseCost
    faddp st(1), st(0)
    fstp baseCost
    fstp st(0)                 ; discard original remaining
    jmp Slab3Start
Slab2Cap:
    fstp st(0)                 ; discard duplicate remaining
    fstp st(0)                 ; discard original remaining
    fld fifteenVal
    fmul REAL8 PTR rate2
    fld baseCost
    faddp st(1), st(0)
    fstp baseCost
    jmp Slab3Start
NoSlab2:
    fstp st(0)                 ; discard non-positive remaining

Slab3Start:
    ; Slab 3 amount = max(G - 25, 0) * rate3.
    fld totalGrid
    fsub REAL8 PTR twentyFiveVal
    ftst
    fstsw ax
    sahf
    jbe NoSlab3
    fmul REAL8 PTR rate3
    fld baseCost
    faddp st(1), st(0)
    fstp baseCost
    jmp ApplyTax
NoSlab3:
    fstp st(0)
ApplyTax:
    fld baseCost
    fmul REAL8 PTR taxFactor
    fstp finalBill
    ret
CalculateBill ENDP

; Caller pushes size then address. Procedure uses standard EBP frame.
; Returns peak start in EAX and peak average in ST(0).
FindPeakWindow PROC
    push ebp
    mov ebp, esp
    push ebx
    push esi
    push edi
    sub esp, 8                 ; local best average REAL8 at [EBP-20]
    mov esi, [ebp+8]           ; array base
    mov ecx, [ebp+12]          ; array size
    mov DWORD PTR [ebp-16], 0  ; best start index
    fldz
    fstp QWORD PTR [ebp-20]    ; best average = 0
    xor ebx, ebx               ; i = 0
PeakLoop:
    mov eax, ecx
    sub eax, 2
    cmp ebx, eax
    jae PeakDone
    fld REAL8 PTR [esi+ebx*8]
    fld REAL8 PTR [esi+ebx*8+8]
    faddp st(1), st(0)
    fld REAL8 PTR [esi+ebx*8+16]
    faddp st(1), st(0)
    fdiv REAL8 PTR threeVal
    ; Compare current average with saved best.
    fld QWORD PTR [ebp-20]
    fxch st(1)
    fcomi st(0), st(1)
    ja NewPeak
    fstp st(0)                 ; discard current average
    fstp st(0)                 ; discard old best copy
    jmp PeakNext
NewPeak:
    fstp QWORD PTR [ebp-20]    ; store current average, pop
    fstp st(0)                 ; discard old best copy
    mov DWORD PTR [ebp-16], ebx
PeakNext:
    inc ebx
    jmp PeakLoop
PeakDone:
    fld QWORD PTR [ebp-20]
    mov eax, DWORD PTR [ebp-16]
    add esp, 8
    pop edi
    pop esi
    pop ebx
    mov esp, ebp
    pop ebp
    ret 8
FindPeakWindow ENDP

FindPeakCall PROC
    push MAX_HOURS
    push OFFSET consumptionArr
    call FindPeakWindow
    mov peakStart, eax
    fstp peakAverage
    ret
FindPeakCall ENDP

DisplayReport PROC USES eax edx
    call Clrscr
    mov edx, OFFSET msgTitle
    call WriteString

    mov edx, OFFSET msgGrid
    call WriteString
    fld totalGrid
    call WriteFloat
    fstp st(0)

    mov edx, OFFSET msgBackup
    call WriteString
    fld totalBackup
    call WriteFloat
    fstp st(0)

    mov edx, OFFSET msgBase
    call WriteString
    fld baseCost
    call WriteFloat
    fstp st(0)

    mov edx, OFFSET msgFinal
    call WriteString
    fld finalBill
    call WriteFloat
    fstp st(0)

    mov edx, OFFSET msgLoad
    call WriteString
    mov eax, loadShedding
    call WriteDec
    mov edx, OFFSET msgSurge
    call WriteString
    mov eax, surgeCount
    call WriteDec
    mov edx, OFFSET msgBrown
    call WriteString
    mov eax, brownoutCount
    call WriteDec
    mov edx, OFFSET msgGlitch
    call WriteString
    mov eax, glitchCount
    call WriteDec
    mov edx, OFFSET msgFault
    call WriteString
    mov eax, highestFault
    call WriteDec
    mov edx, OFFSET msgFaultHour
    call WriteString
    mov eax, highestFaultHour
    call WriteDec
    mov edx, OFFSET msgPeak
    call WriteString
    mov eax, peakStart
    call WriteDec
    mov edx, OFFSET msgPeakAvg
    call WriteString
    fld peakAverage
    call WriteFloat
    fstp st(0)

    ; Irvine32 SetTextColor: foreground | (background << 4).
    ; Light red = 0Ch on black; light green = 0Ah on black.
    cmp surgeCount, 0
    jne CriticalAlert
    cmp glitchCount, 0
    jne CriticalAlert
    mov eax, 0Ah
    call SetTextColor
    mov edx, OFFSET msgOptimal
    call WriteString
    jmp RestoreColor
CriticalAlert:
    mov eax, 0Ch
    call SetTextColor
    mov edx, OFFSET msgCritical
    call WriteString
RestoreColor:
    mov eax, 07h
    call SetTextColor
    mov edx, OFFSET msgDone
    call WriteString
    ret
DisplayReport ENDP

END main
