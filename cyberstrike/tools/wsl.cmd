@echo off
rem Thin passthrough: run a bash command string inside WSL Ubuntu.
rem Usage: wsl.cmd "nmap -sV -sC TARGET"
wsl.exe -d Ubuntu -e bash -lc %*
