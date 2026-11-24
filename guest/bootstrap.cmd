@echo off
wpeinit
for %%D in (C D E F G H I J K L M N O P Q R S T U V W Y Z) do if exist %%D:\WINARM-WORK.ID if exist %%D:\r.cmd (
  call %%D:\r.cmd
  goto :eof
)
echo WORK not found. Initialize manually or attach the correct disk.
