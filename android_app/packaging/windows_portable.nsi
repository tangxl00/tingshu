Unicode True
Name "TingYou"
OutFile "..\TingYou-2.6.2-x64.exe"
RequestExecutionLevel user
SilentInstall silent
AutoCloseWindow true
ShowInstDetails nevershow
Icon "..\windows\runner\resources\app_icon.ico"
SetCompressor /SOLID lzma

Section
  InitPluginsDir
  SetOutPath "$PLUGINSDIR\TingYou"
  File /r "..\build\windows\x64\runner\Release\*"
  ExecWait '"$PLUGINSDIR\TingYou\tingyou.exe"'
SectionEnd
