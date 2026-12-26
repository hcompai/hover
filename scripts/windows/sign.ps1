# Signs a file with the command in HOVER_SIGN; does nothing without one. The command holds no secret: a certificate in a store or a
# signing service signed in beforehand.
function Add-Signature($file) {
    if (!$env:HOVER_SIGN) { return }
    & cmd /c "$env:HOVER_SIGN `"$file`""
    if ($LASTEXITCODE) { throw "$file was not signed" }
    $status = (Get-AuthenticodeSignature $file).Status
    if ($status -ne 'Valid') { throw "$file has a signature that Windows does not trust ($status)" }
}
