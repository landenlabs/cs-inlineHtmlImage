@echo off

@rem Build a self-contained single-file Release exe and copy it to %bindir%
@rem Requires the .NET 10 SDK (dotnet on PATH).

call ..\..\dev-setup.bat

set prog=InlineHtmlImages
set pubdir=%prog%\publish\win-x64

@echo ---- Clean Release %prog%
rmdir /s /q %prog%\obj  2> nul
rmdir /s /q %prog%\bin  2> nul
rmdir /s /q %pubdir%    2> nul

@echo.
@echo ---- Build Release %prog%
dotnet publish %prog%\%prog%.csproj -c Release -r win-x64 -p:PublishSingleFile=true -o %pubdir% -v:minimal

@echo.
@echo ---- Build done
set binbuilt=%pubdir%\%prog%.exe
if not exist "%binbuilt%" (
   echo Failed to build %binbuilt%
   goto _end
)

@echo ---- Copy Release to %bindir%
copy "%binbuilt%" %bindir%\%prog%.exe
ld -hp "%binbuilt%" %bindir%\%prog%.exe

@rem play happy tone
rundll32 user32.dll,MessageBeep

:_end
