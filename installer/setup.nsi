; Установщик RootRunner. Собирается командой python installer/build.py, список файлов она готовит сама.
; Ставит в профиль пользователя, прав администратора не просит. Новую версию сначала распаковывает рядом,
; затем меняет файлы. Если что-то не вышло, прежняя версия возвращается на место.
;
; Ключи: /S — без окон, /UPDATE — обновление из программы: дождаться её закрытия и снова открыть,
; /DIR "папка" — куда ставить. Слово и путь отдельно: "/DIR=папка" в кавычках целиком NSIS не разбирает.

ManifestDPIAware true
RequestExecutionLevel user
SetCompressor /SOLID lzma
SetCompressorDictSize 64
SetDateSave off
AllowSkipFiles off
ShowInstDetails nevershow
ShowUninstDetails nevershow

!include MUI2.nsh
!include LogicLib.nsh
!include FileFunc.nsh
!include WinVer.nsh
!include x64.nsh
!include "${WORK}\files.nsh"

!define EXE "RootRunner.exe"
!define CONNECT "rootrunner-connect.exe"
!define NEW ".rootrunner-new"
!define OLD ".rootrunner-old"
!define KEY "Software\Microsoft\Windows\CurrentVersion\Uninstall\${NAME}"
!define SITE "https://github.com/Rmgs123/RootRunner"

Name "${NAME}"
OutFile "${OUT}"
InstallDir "$LOCALAPPDATA\Programs\${NAME}"
InstallDirRegKey HKCU "${KEY}" "InstallLocation"
BrandingText "RootRunner ${VERSION}"
VIProductVersion "${VERSION}.0"
VIFileVersion "${VERSION}.0"
VIAddVersionKey /LANG=1049 "ProductName" "RootRunner"
VIAddVersionKey /LANG=1049 "CompanyName" "RootRunner"
VIAddVersionKey /LANG=1049 "FileDescription" "Установка RootRunner"
VIAddVersionKey /LANG=1049 "FileVersion" "${VERSION}"
VIAddVersionKey /LANG=1049 "ProductVersion" "${VERSION}"
VIAddVersionKey /LANG=1049 "LegalCopyright" "MIT"

Var Update
Var Bad
Var Old

!define MUI_ICON "icon.ico"
!define MUI_UNICON "icon.ico"
!define MUI_WELCOMEFINISHPAGE_BITMAP "side.bmp"
!define MUI_ABORTWARNING
!define MUI_CUSTOMFUNCTION_GUIINIT Titles

!define MUI_PAGE_CUSTOMFUNCTION_PRE OnlyByHand
!define MUI_PAGE_CUSTOMFUNCTION_LEAVE CheckFolder
!define MUI_DIRECTORYPAGE_TEXT_TOP "Программа поставится только для вас, права администратора не нужны. Моделям и движку нужно около ${MEGABYTES} МБ."
!insertmacro MUI_PAGE_DIRECTORY
!insertmacro MUI_PAGE_INSTFILES
!define MUI_PAGE_CUSTOMFUNCTION_PRE OnlyByHand
!define MUI_FINISHPAGE_TITLE "RootRunner установлена"
!define MUI_FINISHPAGE_TEXT "Программа есть в меню «Пуск». О новых версиях она сообщит сама и без вашего согласия ничего не поставит."
!define MUI_FINISHPAGE_RUN "$INSTDIR\${EXE}"
!define MUI_FINISHPAGE_SHOWREADME ""
!define MUI_FINISHPAGE_SHOWREADME_TEXT "Ярлык на рабочем столе"
!define MUI_FINISHPAGE_SHOWREADME_FUNCTION DesktopShortcut
!insertmacro MUI_PAGE_FINISH

!define MUI_UNCONFIRMPAGE_TEXT_TOP "RootRunner удалится с этого компьютера. Список серверов и настройки останутся в папке $APPDATA\RootRunner, на серверах ничего не изменится."
!insertmacro MUI_UNPAGE_CONFIRM
!insertmacro MUI_UNPAGE_INSTFILES
!insertmacro MUI_LANGUAGE "Russian"

; Файл занят, пока программа запущена.
!macro WAIT_CLOSED UN
Function ${UN}WaitClosed
  StrCpy $1 0
  ${Do}
    ${IfNot} ${FileExists} "$INSTDIR\${EXE}"
      Return
    ${EndIf}
    ClearErrors
    FileOpen $0 "$INSTDIR\${EXE}" a
    ${IfNot} ${Errors}
      FileClose $0
      Return
    ${EndIf}
    ${If} $Update == 1
    ${AndIf} $1 < 60
      IntOp $1 $1 + 1
      Sleep 1000
    ${Else}
      MessageBox MB_RETRYCANCEL|MB_ICONEXCLAMATION "RootRunner ещё работает или файл занят.$\r$\n$\r$\nЗакройте программу и её значок рядом с часами, затем нажмите «Повтор»." /SD IDCANCEL IDRETRY again
      SetErrorLevel 2
      Quit
      again:
    ${EndIf}
  ${Loop}
FunctionEnd
!macroend
!insertmacro WAIT_CLOSED ""
!insertmacro WAIT_CLOSED "un."

; Замену прошлых файлов может держать приложение ИИ. Тогда папка останется до следующего раза.
!macro SWEEP UN
Function ${UN}Sweep
  RMDir /r "$INSTDIR\${NEW}"
  FindFirst $0 $1 "$INSTDIR\${OLD}*"
  ${DoWhile} $1 != ""
    RMDir /r "$INSTDIR\$1"
    FindNext $0 $1
  ${Loop}
  FindClose $0
FunctionEnd
!macroend
!insertmacro SWEEP ""
!insertmacro SWEEP "un."

!macro MakeOld PLACE
  CreateDirectory "$INSTDIR\$Old\${PLACE}"
  CreateDirectory "$INSTDIR\${PLACE}"
!macroend

!macro Swap FILE
  ${If} $Bad == ""
    ClearErrors
    ${If} ${FileExists} "$INSTDIR\${FILE}"
      Rename "$INSTDIR\${FILE}" "$INSTDIR\$Old\${FILE}"
    ${EndIf}
    ; Проверка сбрасывает признак ошибки, поэтому каждый шаг проверяется сам.
    ${If} ${Errors}
      StrCpy $Bad "${FILE}"
    ${Else}
      Rename "$INSTDIR\${NEW}\${FILE}" "$INSTDIR\${FILE}"
      ${If} ${Errors}
        StrCpy $Bad "${FILE}"
      ${EndIf}
    ${EndIf}
  ${EndIf}
!macroend

!macro Restore FILE
  ${If} ${FileExists} "$INSTDIR\$Old\${FILE}"
    Delete "$INSTDIR\${FILE}"
    Rename "$INSTDIR\$Old\${FILE}" "$INSTDIR\${FILE}"
  ${EndIf}
!macroend

!macro Remove FILE
  Delete "$INSTDIR\${FILE}"
!macroend

!macro Leave PLACE
  RMDir "$INSTDIR\${PLACE}"
!macroend

Function .onInit
  ${IfNot} ${AtLeastWin10}
  ${OrIfNot} ${RunningX64}
    MessageBox MB_OK|MB_ICONSTOP "RootRunner работает в Windows 10 и 11, 64 бита." /SD IDOK
    SetErrorLevel 2
    Quit
  ${EndIf}
  System::Call 'kernel32::CreateMutexW(p 0, i 0, w "Local\${NAME}-setup") p .r0 ?e'
  Pop $1
  ${If} $1 = 183
    MessageBox MB_OK|MB_ICONINFORMATION "Установка RootRunner уже идёт." /SD IDOK
    SetErrorLevel 2
    Quit
  ${EndIf}
  ${GetParameters} $0
  ClearErrors
  ${GetOptions} $0 "/UPDATE" $1
  ${IfNot} ${Errors}
    StrCpy $Update 1
  ${EndIf}
  ClearErrors
  ${GetOptions} $0 "/DIR" $1
  ${IfNot} ${Errors}
  ${AndIf} $1 != ""
    StrCpy $INSTDIR $1
  ${EndIf}
FunctionEnd

Function Titles
  ${If} $Update == 1
    SendMessage $HWNDPARENT ${WM_SETTEXT} 0 "STR:Обновление RootRunner до ${VERSION}"
  ${EndIf}
FunctionEnd

Function OnlyByHand
  ${If} $Update == 1
    Abort
  ${EndIf}
FunctionEnd

; Чужую папку не занимаем: внутри появится своя.
Function CheckFolder
  ${IfNot} ${FileExists} "$INSTDIR\${EXE}"
    ${DirState} "$INSTDIR" $0
    ${If} $0 = 1
      MessageBox MB_OKCANCEL|MB_ICONINFORMATION "В этой папке уже что-то есть. RootRunner поставится в отдельную:$\r$\n$INSTDIR\${NAME}" IDOK inside
      Abort
      inside:
      StrCpy $INSTDIR "$INSTDIR\${NAME}"
    ${EndIf}
  ${EndIf}
  ClearErrors
  CreateDirectory "$INSTDIR"
  FileOpen $0 "$INSTDIR\.rootrunner-check" w
  ${If} ${Errors}
    MessageBox MB_OK|MB_ICONEXCLAMATION "В эту папку нельзя записывать без прав администратора. Выберите другую."
    Abort
  ${EndIf}
  FileClose $0
  Delete "$INSTDIR\.rootrunner-check"
FunctionEnd

Function DesktopShortcut
  SetOutPath "$INSTDIR"
  CreateShortcut "$DESKTOP\${NAME}.lnk" "$INSTDIR\${EXE}"
FunctionEnd

Section
  ${If} $Update == 1
    SetAutoClose true
  ${EndIf}
  Call WaitClosed
  Call Sweep
  System::Call 'kernel32::GetTickCount() i .r0'
  StrCpy $Old "${OLD}$0"

  DetailPrint "Распаковка…"
  SetOutPath "$INSTDIR\${NEW}"
  File /r "${WORK}\payload\*.*"
  SetOutPath "$INSTDIR"

  ; Файлы прошлой версии, которых в этой нет.
  ClearErrors
  FileOpen $2 "$INSTDIR\files.txt" r
  ${IfNot} ${Errors}
    FileOpen $3 "$PLUGINSDIR\gone.txt" w
    ${Do}
      ClearErrors
      FileRead $2 $4
      ${If} ${Errors}
        ${ExitDo}
      ${EndIf}
      StrCpy $5 $4 -2
      ${If} $5 != ""
      ${AndIfNot} ${FileExists} "$INSTDIR\${NEW}\$5"
        FileWrite $3 $4
      ${EndIf}
    ${Loop}
    FileClose $2
    FileClose $3
  ${EndIf}

  DetailPrint "Замена файлов…"
  StrCpy $Bad ""
  !insertmacro EachFolder MakeOld
  !insertmacro EachFile Swap
  ${If} $Bad != ""
    !insertmacro EachFile Restore
    Call Sweep
    DetailPrint "Файл занят: $Bad"
    SetErrorLevel 2
    ${If} $Update == 1
      MessageBox MB_OK|MB_ICONEXCLAMATION "Обновление не установлено: занят файл $Bad.$\r$\n$\r$\nПрежняя версия осталась на месте." /SD IDOK
      Exec '"$INSTDIR\${EXE}"'
    ${Else}
      MessageBox MB_OK|MB_ICONEXCLAMATION "Установка не выполнена: занят файл $Bad." /SD IDOK
    ${EndIf}
    Quit
  ${EndIf}

  ClearErrors
  FileOpen $2 "$PLUGINSDIR\gone.txt" r
  ${IfNot} ${Errors}
    ${Do}
      ClearErrors
      FileRead $2 $4
      ${If} ${Errors}
        ${ExitDo}
      ${EndIf}
      StrCpy $5 $4 -2
      Delete "$INSTDIR\$5"
      ${GetParent} "$5" $6
      ${DoWhile} $6 != ""
        RMDir "$INSTDIR\$6"
        ${GetParent} "$6" $6
      ${Loop}
    ${Loop}
    FileClose $2
  ${EndIf}
  Call Sweep

  WriteUninstaller "$INSTDIR\uninstall.exe"
  CreateShortcut "$SMPROGRAMS\${NAME}.lnk" "$INSTDIR\${EXE}"
  WriteRegStr HKCU "${KEY}" "DisplayName" "${NAME}"
  WriteRegStr HKCU "${KEY}" "DisplayVersion" "${VERSION}"
  WriteRegStr HKCU "${KEY}" "DisplayIcon" "$INSTDIR\${EXE}"
  WriteRegStr HKCU "${KEY}" "Publisher" "RootRunner"
  WriteRegStr HKCU "${KEY}" "URLInfoAbout" "${SITE}"
  WriteRegStr HKCU "${KEY}" "InstallLocation" "$INSTDIR"
  WriteRegStr HKCU "${KEY}" "UninstallString" '"$INSTDIR\uninstall.exe"'
  WriteRegStr HKCU "${KEY}" "QuietUninstallString" '"$INSTDIR\uninstall.exe" /S'
  WriteRegDWORD HKCU "${KEY}" "EstimatedSize" ${KILOBYTES}
  WriteRegDWORD HKCU "${KEY}" "NoModify" 1
  WriteRegDWORD HKCU "${KEY}" "NoRepair" 1
SectionEnd

Function .onInstSuccess
  ${If} $Update == 1
    Exec '"$INSTDIR\${EXE}"'
  ${EndIf}
FunctionEnd

; Сюда попадает сбой распаковки, например кончилось место. Прежние файлы к этому времени ещё не тронуты.
Function .onInstFailed
  SetOutPath "$TEMP"
  RMDir /r "$INSTDIR\${NEW}"
  RMDir "$INSTDIR"
  SetErrorLevel 2
  ${If} $Update == 1
  ${AndIf} ${FileExists} "$INSTDIR\${EXE}"
    MessageBox MB_OK|MB_ICONEXCLAMATION "Обновление не установлено. Прежняя версия осталась на месте." /SD IDOK
    Exec '"$INSTDIR\${EXE}"'
  ${EndIf}
FunctionEnd

Section Uninstall
  Call un.WaitClosed
  ; Соединитель держат приложения ИИ. Пока он занят, не удаляем ничего.
  ${Do}
    Delete "$INSTDIR\${CONNECT}"
    ${IfNot} ${FileExists} "$INSTDIR\${CONNECT}"
      ${ExitDo}
    ${EndIf}
    MessageBox MB_RETRYCANCEL|MB_ICONEXCLAMATION "К RootRunner подключено приложение ИИ. Закройте его и нажмите «Повтор»." /SD IDCANCEL IDRETRY more
    SetErrorLevel 2
    Quit
    more:
  ${Loop}
  SetOutPath "$TEMP"
  !insertmacro EachFile Remove
  !insertmacro EachFolderBack Leave
  Call un.Sweep
  Delete "$INSTDIR\uninstall.exe"
  RMDir "$INSTDIR"
  Delete "$SMPROGRAMS\${NAME}.lnk"
  Delete "$DESKTOP\${NAME}.lnk"
  RMDir /r "$APPDATA\${NAME}\updates"
  DeleteRegKey HKCU "${KEY}"
SectionEnd
