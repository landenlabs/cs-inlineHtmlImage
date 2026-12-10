@echo off

set prog=InlineHtmlImages

@echo ---- Clean %prog%
dotnet clean %prog%.sln -v:minimal
rmdir /s /q %prog%\obj      2> nul
rmdir /s /q %prog%\bin      2> nul
rmdir /s /q %prog%\publish  2> nul
