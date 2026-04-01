#
# .SYNOPSIS
#    This script will change the dump configuration without requiring a reboot.
#    Prerequisites (Links below):     
#    Kdbgctrl.exe (From the Debugging Tools for Windows.)
#    Changes the dump configuration of a VM while it's running without the need to reboot it. 
#    Which is to say, you can change the dump configuration from Kernel to Full without a reboot.
#    Easily create a DedicatedDump File for an online VM needing a memory dump so the page file does not have to be modified. 
#    Modifies the dump type of a server without needing a restart using the kdbgctrl.exe application.

# .RESOLVES
#  Normally, modifying dump settings to debug an issue requires 
#  1) a restart for the settings to apply and 
#  2) changing the page file settings so the server accommodates the size of the dump. 
#  This script easily handles both issues to make dump collection easier so the VM does not need to restart or have the Page file modified.
# .NOTES
#    Name: win-dumpconfigurator.ps1
#    Author: Microsoft CSS
#    Version: 1.2
#    Created: 2021-Mar-1
# 
# .EXAMPLE
#    ./win-dumpconfigurator.ps1 -DumpType full -DumpFile C:\Dumps\Memory.dmp -DedicatedDumpFile D:\dd.sys
# .LINK
#    Debugging Tools for Windows -- https://docs.microsoft.com/en-us/windows-insider/flight-hub/
#
Param(
[parameter()] [switch]$OneDump,
[parameter()] [ValidateSet("active", "automatic", "full", "kernel", "mini" )] [string]$DumpType,
[parameter()] [string]$DumpFile,
[parameter()] [string]$DedicatedDumpFile)

# Initialize script
. .\src\windows\common\setup\init.ps1

if (!$DumpType) 
{
    Write-Host "DumpType, VMname, and Resource group *MUST* all be specified. "
    Write-Output "Valid dump types include active, automatic, full, kernel, or mini."
    break
}

## Add any registry prereqs to the script
## For example, if you want to use a DedicatedDumpFile, you'll need to make sure the key exists.
$CrashCtrlPath = "HKLM:\SYSTEM\CurrentControlSet\Control\CrashControl"
$CrashDumpEnabledValue = "CrashDumpEnabled"
$CrashDumpEnabledData = (Get-ItemProperty -Path $CrashCtrlPath).$CrashDumpEnabledValue

$DDFileLength = $DedicatedDumpFile.Length
$DumpFileLenth = $DumpFile.Length

if (!$CrashDumpEnabledData) 
{
    Log-Output "Getting the value of $CrashDumpEnabledValue failed. Verify the key is present and contains a value. The default value should be 7."
    Log-Output "Unable to continue, exiting..."
    exit 
}

# Map dump type to human-readable registry description
$dumpTypeMap = @{
    "mini"      = "Small Memory Dump (CrashDumpEnabled=3)"
    "kernel"    = "Kernel Memory Dump (CrashDumpEnabled=2)"
    "full"      = "Complete Memory Dump (CrashDumpEnabled=1)"
    "automatic" = "Automatic Memory Dump (CrashDumpEnabled=7)"
    "active"    = "Active Memory Dump (CrashDumpEnabled=1+FilterPages)"
}

# Log the current configuration before changes
$currentDumpTypeDesc = switch ($CrashDumpEnabledData) {
    0 { "None (0)" }
    1 { "Complete/Full (1)" }
    2 { "Kernel (2)" }
    3 { "Small/Mini (3)" }
    7 { "Automatic (7)" }
    default { "Unknown ($CrashDumpEnabledData)" }
}
Log-Output "Current dump configuration: $currentDumpTypeDesc"
Log-Output "Requested dump type: $DumpType ($($dumpTypeMap[$DumpType]))"

if ($DumpFileLenth -gt 0) 
{    
    Set-ItemProperty -Path $CrashCtrlPath -Name DumpFile -Value $DumpFile
    Log-Output "DumpFile path set to: $DumpFile"
}

if ($DDFileLength -gt 0) 
{
    if ($DedicatedDumpFile -eq "delete") 
    {
        if ([bool]((Get-itemproperty -Path "HKLM:\SYSTEM\CurrentControlSet\Control\CrashControl").DedicatedDumpFile)) 
        {
            Remove-ItemProperty -Path $CrashCtrlPath -Name DedicatedDumpFile
            Log-Output "DedicatedDumpFile registry value removed."
        }

    }else
    {
        Set-ItemProperty -Path $CrashCtrlPath -Name DedicatedDumpFile -Value $DedicatedDumpFile
        Log-Output "DedicatedDumpFile set to: $DedicatedDumpFile"
    }

}

# This is to clear the CrashDumpEnabled Key before kdbgctrl.exe sets it. This is helpful in scenarios where you want to 
# use a DedicatedDump File but you do not wish to change the dump type.
Set-ItemProperty -Path $CrashCtrlPath -Name CrashDumpEnabled -Value 0
$kdbgctrl_return = .\src\windows\common\tools\kdbgctrl.exe -sd $DumpType

if ($OneDump -eq "True")
{
 # Restore orignal CrashDumpEnabled value. This is helpful when you might not want to leave a system configured for a 
 # complete dump because of the downtime involved in writing out the dump. Which is to say, change the dump configuration
 # for the next bugcheck only.
    Set-ItemProperty -Path $CrashCtrlPath -Name CrashDumpEnabled -Value $CrashDumpEnabledValue
    Log-Output "OneDump mode: dump type will revert to $currentDumpTypeDesc after next bugcheck."
}

# Parse kdbgctrl output - surface meaningful results, suppress internal debug traces
$kdbgctrl_output = ($kdbgctrl_return | Out-String).Trim()

if ($kdbgctrl_output -match "Successfully updated") 
{
    Log-Output "Successfully updated dump settings to '$DumpType' via kdbgctrl."
}
elseif ($kdbgctrl_output -match "Error|Failed|unable") 
{
    Log-Error "kdbgctrl reported an error while setting dump type to '$DumpType'."
    Log-Error "kdbgctrl output: $kdbgctrl_output"
    return $STATUS_ERROR
}
else 
{
    # Unexpected output - log it for diagnostics but note it may not indicate failure
    Log-Warning "kdbgctrl returned unexpected output. Verifying configuration..."
    Log-Debug "Raw kdbgctrl output: $kdbgctrl_output"
}

# Verify final configuration by reading back from registry
$finalDumpEnabled = (Get-ItemProperty -Path $CrashCtrlPath).CrashDumpEnabled
$finalDumpFile = (Get-ItemProperty -Path $CrashCtrlPath).DumpFile
$finalDDFile = (Get-ItemProperty -Path $CrashCtrlPath -ErrorAction SilentlyContinue).DedicatedDumpFile

$finalDumpTypeDesc = switch ($finalDumpEnabled) {
    0 { "None (0)" }
    1 { "Complete/Full (1)" }
    2 { "Kernel (2)" }
    3 { "Small/Mini (3)" }
    7 { "Automatic (7)" }
    default { "Unknown ($finalDumpEnabled)" }
}

Log-Output "Verified dump configuration:"
Log-Output "  CrashDumpEnabled : $finalDumpTypeDesc"
Log-Output "  DumpFile         : $finalDumpFile"
if ($finalDDFile) 
{
    Log-Output "  DedicatedDumpFile: $finalDDFile"
}

return $STATUS_SUCCESS
