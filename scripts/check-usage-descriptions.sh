#!/bin/bash
# Every NS*UsageDescription in an Info.plist needs French and Vietnamese in the sibling InfoPlist.xcstrings (#326).
# Prints "Usage description (#326): <plist>: <key> missing <lang>" and exits 1 when one is missing.
# Usage: scripts/check-usage-descriptions.sh [ROOT]
set -euo pipefail

if [ $# -gt 0 ]; then
  cd "$1"
else
  cd "$(dirname "$0")/.."
fi

plists=()
while IFS= read -r file; do
  plists+=("$file")
done < <(find . \( -name .build -o -name .swiftpm -o -name DerivedData \) -prune -o -name Info.plist -type f -print | LC_ALL=C sort)

if [ ${#plists[@]} -eq 0 ]; then
  echo "Usage description check passed: 0 Info.plist file(s)."
  exit 0
fi

findings="$(perl -MJSON::PP -e '
  use strict;
  use warnings;
  for my $plist (@ARGV) {
    open my $fh, "<", $plist or die "$plist: $!";
    local $/;
    my $xml = <$fh>;
    close $fh;
    my @keys = $xml =~ m{<key>(NS\w*UsageDescription)</key>}g;
    next unless @keys;
    my $catalog = $plist;
    $catalog =~ s/Info\.plist\z/InfoPlist.xcstrings/;
    my %have;
    if (-f $catalog) {
      open my $ch, "<", $catalog or die "$catalog: $!";
      local $/;
      my $data = JSON::PP->new->decode(<$ch>);
      close $ch;
      my $strings = $data->{strings} || {};
      for my $key (@keys) {
        my $locs = $strings->{$key}{localizations} || {};
        for my $lang (qw(fr vi)) {
          my $value = $locs->{$lang}{stringUnit}{value} // "";
          print "Usage description (#326): $plist: $key missing $lang\n" if $value eq "";
        }
      }
    } else {
      print "Usage description (#326): $plist: missing InfoPlist.xcstrings\n";
    }
  }
' "${plists[@]}")"

if [ -n "$findings" ]; then
  printf '%s\n' "$findings"
  echo "Usage description check failed." >&2
  exit 1
fi
echo "Usage description check passed: ${#plists[@]} Info.plist file(s)."
