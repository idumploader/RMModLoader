# BSMP availability gate. The numbered subsystem files load after this file.

$imported ||= {}
if not $imported["IDL-BSMP"]
$imported["IDL-BSMP"] = "1.0"

if not Object.const_defined?(:SteamAPI)
  p "Multiplayer isn't available"
else
  module BSMP
  end
end

end # not $imported["IDL-BSMP"]
