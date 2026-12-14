/// Validates a new backup passphrase without changing its contents.
String? validateBackupPassphrase(String passphrase, String confirmation) {
  if (passphrase.runes.length < 8) {
    return 'يجب أن تتكون كلمة المرور من ثمانية أحرف على الأقل.';
  }
  if (passphrase != confirmation) {
    return 'كلمتا المرور غير متطابقتين.';
  }
  return null;
}
