#!/bin/bash
# Fails on a user-facing string literal in package code that is not localized (#90, #298). In a package, a bare
# SwiftUI literal such as Text("Save") is looked up in the app's main bundle, not in the package's String Catalog,
# so it is never translated: package code passes text through localized("...") (Bundle.module) or Text(verbatim:)
# for text that has no words. Prints one line per finding, "Localization (#90): <path>:<line>: <literal>", and
# exits 1 if any. A #Preview { ... } block is skipped by brace depth, so code after the preview is still checked.
# Text("…", bundle: .module) is already localized and is not a finding. The app target is not scanned.
# Usage: scripts/check-localization.sh [ROOT]    ROOT defaults to the repository root
set -euo pipefail

if [ $# -gt 0 ]; then
  cd "$1"
else
  cd "$(dirname "$0")/.."
fi

[ -d Packages ] || { echo "Localization check passed: 0 Swift file(s)."; exit 0; }

swift_files=()
while IFS= read -r file; do
  swift_files+=("${file#./}")
done < <(find ./Packages \
  \( -name .build -o -name .swiftpm -o -name DerivedData -o -name Tests \) -prune \
  -o -path '*/Sources/*' -type f -name '*.swift' -print | LC_ALL=C sort)

if [ ${#swift_files[@]} -eq 0 ]; then
  echo "Localization check passed: 0 Swift file(s)."
  exit 0
fi

findings="$(perl -e '
  use strict;
  use warnings;
  my %views = map { $_ => 1 } qw(
    Text Button Label Toggle Section TextField SecureField Picker LabeledContent Link Menu
    NavigationLink ContentUnavailableView Stepper DatePicker GroupBox DisclosureGroup Tab
    LocalizedStringKey
  );
  my %modifiers = map { $_ => 1 } qw(
    navigationTitle navigationSubtitle accessibilityLabel accessibilityHint accessibilityValue
    alert confirmationDialog help badge
  );

  sub line_of {
    my ($src, $at) = @_;
    return 1 + scalar(() = substr($src, 0, $at) =~ /\n/g);
  }

  sub skip_interpolation {
    my ($src, $i, $body) = @_;
    my $n = length $src;
    $$body .= "\\(";
    $i += 2;
    my $depth = 1;
    while ($i < $n && $depth > 0) {
      if (substr($src, $i, 3) eq q{"""}) {
        my ($next, $inner) = skip_string($src, $i, q{"""}, 1);
        $$body .= q{"""} . $inner . q{"""};
        $i = $next;
        next;
      }
      if (substr($src, $i, 1) eq q{"}) {
        my ($next, $inner) = skip_string($src, $i, q{"}, 1);
        $$body .= q{"} . $inner . q{"};
        $i = $next;
        next;
      }
      my $c = substr($src, $i, 1);
      $$body .= $c;
      $depth++ if $c eq "(";
      $depth-- if $c eq ")";
      $i++;
    }
    return $i;
  }

  sub skip_string {
    my ($src, $i, $quote, $nested) = @_;
    my $n = length $src;
    my $body = "";
    if ($quote eq q{"""}) {
      $i += 3;
      while ($i + 2 < $n && substr($src, $i, 3) ne q{"""}) {
        if (!$nested && substr($src, $i, 2) eq "\\(") {
          $i = skip_interpolation($src, $i, \$body);
          next;
        }
        $body .= substr($src, $i, 1);
        $i++;
      }
      $i += 3 if $i < $n;
    } else {
      $i++;
      while ($i < $n) {
        if (substr($src, $i, 2) eq "\\(") {
          $i = skip_interpolation($src, $i, \$body);
          next;
        }
        my $c = substr($src, $i, 1);
        last if $c eq q{"};
        if ($c eq "\\" && $i + 1 < $n) {
          $body .= substr($src, $i, 2);
          $i += 2;
          next;
        }
        $body .= $c;
        $i++;
      }
      $i++ if $i < $n && substr($src, $i, 1) eq q{"};
    }
    return ($i, $body);
  }

  sub has_bundle_argument {
    my ($src, $i) = @_;
    my $n = length $src;
    my $depth = 0;
    while ($i < $n) {
      my $c = substr($src, $i, 1);
      if ($c eq "(") { $depth++; $i++; next; }
      if ($c eq ")") { return 0 if $depth == 0; $depth--; $i++; next; }
      if (substr($src, $i, 3) eq q{"""}) {
        $i += 3;
        $i += 3 while $i < $n && substr($src, $i, 3) ne q{"""};
        next;
      }
      if ($c eq q{"}) {
        $i++;
        $i++ while $i < $n && !(substr($src, $i, 1) eq q{"} && substr($src, $i - 1, 1) ne "\\");
        $i++;
        next;
      }
      if ($depth == 0 && substr($src, $i) =~ /\A\s*bundle\s*:/) { return 1; }
      $i++;
    }
    return 0;
  }

  sub call_name {
    my ($src, $quote_at) = @_;
    my $j = $quote_at - 1;
    $j-- while $j >= 0 && substr($src, $j, 1) =~ /\s/;
    return if $j < 0;
    my $kind = substr($src, $j, 1);
    return unless $kind eq "(" || $kind eq ":";
    $j--;
    $j-- while $j >= 0 && substr($src, $j, 1) =~ /\s/;
    my $end = $j;
    $j-- while $j >= 0 && substr($src, $j, 1) =~ /[A-Za-z0-9_]/;
    my $name = substr($src, $j + 1, $end - $j);
    return unless length $name;
    if ($kind eq ":") { return $name if $name eq "prompt"; return; }
    return $name if $views{$name} || $modifiers{$name};
    return;
  }

  sub words_left {
    my ($body) = @_;
    1 while $body =~ s/\\\((?:[^()]|\((?:[^()]|\([^()]*\))*\))*\)//g;
    return $body =~ /[[:alpha:]]/;
  }

  for my $path (@ARGV) {
    open my $fh, "<", $path or die "$path: $!";
    local $/;
    my $src = <$fh>;
    close $fh;
    my $n = length $src;
    my $i = 0;
    my $preview = 0;
    while ($i < $n) {
      my $c = substr($src, $i, 1);
      if (substr($src, $i, 2) eq "//") {
        $i += 2;
        $i++ while $i < $n && substr($src, $i, 1) ne "\n";
        next;
      }
      if (substr($src, $i, 2) eq "/*") {
        $i += 2;
        $i++ while $i < $n && substr($src, $i, 2) ne "*/";
        $i += 2 if $i < $n;
        next;
      }
      if ($preview && substr($src, $i, 3) ne q{"""} && $c ne q{"}) {
        if ($c eq "{") { $preview++; }
        elsif ($c eq "}") { $preview--; }
        $i++;
        next;
      }
      if (!$preview && substr($src, $i, 8) eq "#Preview") {
        $i += 8;
        $i++ while $i < $n && substr($src, $i, 1) ne "{";
        $preview = 1;
        $i++ if $i < $n;
        next;
      }
      if (substr($src, $i, 3) eq q{"""} || $c eq q{"}) {
        my $quote = substr($src, $i, 3) eq q{"""} ? q{"""} : q{"};
        my $name = call_name($src, $i);
        my $at = $i;
        my ($next, $body) = skip_string($src, $i, $quote);
        if (!$preview && $name && words_left($body) && !has_bundle_argument($src, $next)) {
          my $line = line_of($src, $at);
          $body =~ s/\n/ /g;
          print "Localization (#90): $path:$line: \"$body\"\n";
        }
        $i = $next;
        next;
      }
      $i++;
    }
  }
' "${swift_files[@]}")"

if [ -n "$findings" ]; then
  printf '%s\n' "$findings"
  echo "Localization check failed: $(printf '%s\n' "$findings" | wc -l | tr -d ' ') unlocalized literal(s)." >&2
  exit 1
fi
echo "Localization check passed: ${#swift_files[@]} Swift file(s)."
