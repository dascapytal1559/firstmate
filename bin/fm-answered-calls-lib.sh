#!/usr/bin/env bash
# fm-answered-calls-lib.sh - find the captain calls he has already answered.
#
# bin/fm-captain-hold.sh is the only caller: its `hold` refuses a new call
# that matches one he answered, and its read-only `answered` subcommand is the
# same search for anyone who wants to look first. That script's header owns
# both commands' contracts; this file owns how a row is read and scored.
#
# A call he answered is a row of the markdown backlog or of its Done archive
# whose body carries a resolution record labelled `Captain decision:` (his
# words, written by fm-captain-hold.sh or the retired fm-decision-hold.sh).
# A record labelled `Reconciliation evidence:` is never his words and never
# makes a row answered. Done or not does not matter: a released work item
# also carries his answer. The newest record with his words is the one read:
# its text, extended over blank lines only while that keeps matching its
# recorded `Decision digest:` (else its first paragraph), and its
# `Recorded at:` time when the record has one. A record's `Question asked:`
# line keeps the hold reason he answered, which a released row no longer
# shows; a row whose own reason is gone is read with its newest such question.
#
# The score is the wording match the 6 Dec 2026 session-coherence
# investigation replayed over a month of real calls: TF-IDF over the words of
# four or more letters outside a stop list, the document being a call's title
# (twice), its decoded hold reason and its id, weighted (1 + ln tf) x
# ln(1 + N / (df + 1)) over every captain-call row (kind captain, a hold
# reason, a hold origin or a resolution record), and compared by cosine. A
# call that names a URL or a #number is never a repeat of one that names
# others and not one of its own: pull/22 and pull/23, or one repository's
# pull/22 and another's, are different questions however alike their words.
# A URL and its shorthand (#22, or !22 for a GitLab merge request) are the
# same item, and a written "PR 22" or "MR 22" is that shorthand.
#
# fm_answered_calls <mode> <backlog-file> <backlog-label> <archive-file|''> <archive-label>
#   Reads the mode's inputs from the environment and prints to stdout:
#   match   FM_ANSWERED_QUERY, FM_ANSWERED_EXCLUDE (space-separated ids never
#           returned by score), FM_ANSWERED_REASON (an excluded row is still
#           returned, at match 1.00, when a question he answered on it is
#           this reason, whitespace aside), FM_ANSWERED_LINE (lowest score
#           shown), FM_ANSWERED_LIMIT, FM_ANSWERED_WORDS (characters of his
#           words shown, 0 = all):
#           one block per answered call at or over the line, best first, each
#           followed by his words on up to three other answered rows whose
#           title, reason or body names its id.
#   id      FM_ANSWERED_ID: every answered record with that id, whole.
#   recent  FM_ANSWERED_NOW (epoch seconds), FM_ANSWERED_HOURS,
#           FM_ANSWERED_MAX_CHARS, FM_ANSWERED_HEADER: the calls whose
#           `Recorded at:` lies within the last HOURS, newest first, as one
#           section no longer than MAX_CHARS, or nothing when there are none.
#   Exits 0, or 2 when a file it was given cannot be read.
#
# Source this file; it defines functions only. Needs perl with its core
# modules, which bin/fm-hold-reason-lib.sh already needs.

fm_answered_calls() {  # <mode> <backlog> <backlog-label> <archive> <archive-label>
  perl - "$@" <<'PERL'
use strict;
use warnings;
use Digest::SHA qw(sha256_hex);
use MIME::Base64 qw(decode_base64 encode_base64);
use Encode qw(decode encode);
use Time::Local qw(timegm);

my ($mode, @files) = @ARGV;
binmode STDOUT;

my %STOP = map { $_ => 1 } qw(
  that this with from have will would should could then than them they their
  there what when which while where been being into also only just more most
  some such each other over under after before about against between through
  during does doing done make made need needs want wants take taken keep kept
  still already call calls captain firstmate report data recommended option
  options answer answers question asked never answered security whether check);
my $ANNOTATION = qr/\s*\((?:(?:repo|kind|hold|hold-kind|hold-until|priority|blocked-by|merged):[^)]*|(?:since|done|reported|merged) \d{4}-\d\d-\d\d[^)]*)\)/;

sub text { my $bytes = shift; return decode('UTF-8', $bytes) }
sub out { print encode('UTF-8', join('', @_)) }
sub cut {
  my ($s, $n) = @_;
  return $s if !$n || length($s) <= $n;
  return substr($s, 0, $n - 3) . '...';
}
sub flat { my $s = shift; $s =~ s/\s*\n\s*/ \/ /g; $s =~ s/\s+/ /g; $s =~ s/^\s+|\s+$//g; return $s }

sub decode_reason {
  my $v = shift;
  return $v unless $v =~ /^fm-hold-v1:([A-Za-z0-9+\/]*={0,2})$/;
  my $bytes = decode_base64($1);
  return $v unless encode_base64($bytes, '') eq $1;
  return $bytes;
}

# The newest resolution record that holds his words: its text and time, and
# the questions asked on every record that holds his words, newest first.
sub his_words {
  my @body = @{ shift() };
  my (@found, @asked);
  for (my $i = 0; $i < @body; $i++) {
    next unless $body[$i] =~ /^Resolution recorded by fm-(?:captain|decision)-hold\.$/;
    my ($digest, $at, $label, $asked) = ('', '', -1, '');
    for (my $j = $i + 1; $j < @body; $j++) {
      last if $body[$j] =~ /^Resolution recorded by /;
      $digest = $1 if $body[$j] =~ /^Decision digest: (\S+)/;
      $at = $1 if $body[$j] =~ /^Recorded at: (\S+)/;
      $asked = decode_reason($1) if $body[$j] =~ /^Question asked: (.+)$/;
      if ($body[$j] eq 'Captain decision:') { $label = $j; last }
      last if $body[$j] eq 'Reconciliation evidence:';
    }
    next if $label < 0;
    push @asked, $asked if $asked ne '';
    next if @found;
    my @lines;
    my ($first, $whole) = ('', '');
    for (my $j = $label + 1; $j < @body; $j++) {
      last if $body[$j] =~ /^Resolution recorded by /;
      if ($body[$j] eq '' && !@lines) { next }
      push @lines, $body[$j];
      my $sofar = join("\n", @lines);
      $sofar =~ s/\n+$//;
      $first = $sofar if $first eq '' && ($j + 1 >= @body || $body[$j + 1] eq '');
      if ($digest ne '' && sha256_hex($sofar) eq $digest) { $whole = $sofar; last }
    }
    my $words = $whole ne '' ? $whole : $first ne '' ? $first : join("\n", @lines);
    $words =~ s/\n+(?:Selected answer: .*)?$//;
    @found = ($words, $at);
  }
  return @found ? (@found, \@asked) : ();
}

sub read_rows {
  my ($path, $label) = @_;
  my @rows;
  return \@rows if !defined $path || $path eq '';
  open(my $fh, '<:raw', $path) or return undef;
  my $cur;
  while (my $line = <$fh>) {
    $line =~ s/\r?\n$//;
    if ($line =~ /^- \[(.)\] (\S+) - (.*)$/) {
      $cur = { done => $1 eq 'x', id => $2, head => $3, body => [], where => $label };
      push @rows, $cur;
    } elsif (defined $cur && ($line eq '' || $line =~ /^\s/)) {
      (my $b = $line) =~ s/^  //;
      push @{ $cur->{body} }, $b;
    } else {
      undef $cur;
    }
  }
  close $fh;
  for my $r (@rows) {
    my $head = $r->{head};
    $r->{kind} = $head =~ /\(kind: ([a-z]+)\)/ ? $1 : '';
    $r->{date} = $head =~ /\((?:done|reported) (\d{4}-\d\d-\d\d)\)/ ? $1 : '';
    $r->{reason} = $head =~ /\(hold: ([^)]*)\)/ ? decode_reason($1) : '';
    ($r->{title} = $head) =~ s/$ANNOTATION//g;
    $r->{title} =~ s/\s+$//;
    $r->{origin} = (grep { /^Captain hold origin: \S/ } @{ $r->{body} }) ? 1 : 0;
    my ($words, $at, $asked) = his_words($r->{body});
    $r->{words} = $words;
    $r->{at} = $at // '';
    $r->{answered} = defined $words;
    $r->{asked} = $asked // [];
    $r->{reason} = $r->{asked}[0] if $r->{reason} eq '' && @{ $r->{asked} };
    $r->{call} = $r->{kind} eq 'captain' || $r->{reason} ne '' || $r->{origin}
      || grep { /^Resolution recorded by fm-(?:captain|decision)-hold\.$/ } @{ $r->{body} };
  }
  return \@rows;
}

my @rows;
while (@files >= 2) {
  my ($path, $label) = splice(@files, 0, 2);
  my $got = read_rows($path, $label);
  if (!defined $got) { print STDERR "cannot read $label\n"; exit 2 }
  push @rows, @$got;
}

sub when {
  my $r = shift;
  if ($r->{at} =~ /^(\d{4}-\d\d-\d\d)T(\d\d:\d\d)/) { return "$1 $2Z" }
  return $r->{date} ne '' ? $r->{date} : 'date not recorded';
}

sub block {
  my ($r, $words_max, $score) = @_;
  my $s = defined $score ? sprintf(', match %.2f', $score) : '';
  out("  $r->{id} (answered ", when($r), "$s, recorded in $r->{where})\n");
  out('    question: ', flat(text($r->{title})), "\n");
  out('    his words: ', cut(flat(text($r->{words})), $words_max), "\n");
}

if ($mode eq 'match') {
  my %exclude = map { $_ => 1 } split ' ', ($ENV{FM_ANSWERED_EXCLUDE} // '');
  my $squash = sub { my $s = shift; $s =~ s/\s+/ /g; $s =~ s/^ | $//g; return $s };
  my $reason = $squash->($ENV{FM_ANSWERED_REASON} // '');
  my $line = $ENV{FM_ANSWERED_LINE} // 0;
  my $limit = $ENV{FM_ANSWERED_LIMIT} // 3;
  my $words_max = $ENV{FM_ANSWERED_WORDS} // 0;
  my @calls = grep { $_->{call} } @rows;
  my (%df, %docs);
  my $toks = sub {
    my $s = lc shift;
    return grep { !$STOP{$_} } ($s =~ /([a-z][a-z0-9]{3,})/g);
  };
  for my $i (0 .. $#calls) {
    my $r = $calls[$i];
    (my $idw = $r->{id}) =~ tr/-/ /;
    my @d = $toks->("$r->{title} $r->{title} $r->{reason} $idw");
    $docs{$i} = \@d;
    my %seen;
    $df{$_}++ for grep { !$seen{$_}++ } @d;
  }
  # The URLs and shorthands (#N, or !N for a GitLab merge request) a text
  # names; a written "PR 22", "pull request 22" or "issue 22" is #22, and
  # "MR 30" or "merge request 30" is !30. A forge URL is kept up to its
  # /pull/N, /merge_requests/N or /issues/N, and its shorthand is kept apart:
  # it meets only a bare shorthand on the other side, so a URL and the
  # shorthand for it are one item while two URLs are one item only when they
  # match.
  my $refs = sub {
    my (%named, %short);
    for my $u (lc(shift) =~ m{(https?://[^\s<>()\[\]"']+|\b(?:pr|pull request|issue|mr|merge request)\s*#?\d+|[#!]\d+)}g) {
      if ($u =~ m{^https?://}) {
        $u =~ s{[/.,;:!?]+$}{};
        if ($u =~ m{^(https?://.+?/(pull|merge_requests|issues)/(\d+))(?:[/?#]|$)}) {
          $named{$1} = 1;
          $short{($2 eq 'merge_requests' ? '!' : '#') . $3} = 1;
        } else {
          $named{$u} = 1;
        }
      } elsif ($u =~ /^[#!]\d+$/) {
        $named{$u} = 1;
      } elsif ($u =~ /^(\D+?)\s*#?(\d+)$/) {
        $named{($1 eq 'mr' || $1 eq 'merge request' ? '!' : '#') . $2} = 1;
      }
    }
    return { named => \%named, short => \%short };
  };
  my $meets = sub {
    my ($x, $y) = @_;
    for (keys %{ $x->{named} }) { return 1 if $y->{named}{$_} || $y->{short}{$_} }
    for (keys %{ $y->{named} }) { return 1 if $x->{short}{$_} }
    return 0;
  };
  my %refs = map { $_ => $refs->("$calls[$_]{title} $calls[$_]{reason}") } 0 .. $#calls;
  my $n = @calls || 1;
  my $vec = sub {
    my %tf;
    $tf{$_}++ for @{ shift() };
    my %v = map { $_ => (1 + log($tf{$_})) * log(1 + $n / (($df{$_} // 0) + 1)) } keys %tf;
    my $norm = 0;
    $norm += $_ * $_ for values %v;
    $norm = sqrt($norm) || 1;
    $_ /= $norm for values %v;
    return \%v;
  };
  my @query = $toks->($ENV{FM_ANSWERED_QUERY} // '');
  my $q = $vec->(\@query);
  my $qrefs = $refs->($ENV{FM_ANSWERED_QUERY} // '');
  my @hits;
  for my $i (0 .. $#calls) {
    my $r = $calls[$i];
    next if !$r->{answered};
    if ($exclude{ $r->{id} }) {
      push @hits, [1, $r] if $reason ne '' && grep { $squash->($_) eq $reason } @{ $r->{asked} };
      next;
    }
    next if %{ $qrefs->{named} } && %{ $refs{$i}{named} } && !$meets->($qrefs, $refs{$i});
    my $v = $vec->($docs{$i});
    my $s = 0;
    $s += $q->{$_} * ($v->{$_} // 0) for keys %$q;
    push @hits, [$s, $r] if $s > 0 && $s >= $line;
  }
  @hits = sort { $b->[0] <=> $a->[0] } @hits;
  splice(@hits, $limit) if @hits > $limit;
  # A later answer often sits on another row that only names the matched one
  # (a follow-up worker's row, say): show his words there too, or a reader
  # takes his first answer for his last.
  for my $hit (@hits) {
    block($hit->[1], $words_max, $hit->[0]);
    my $id = $hit->[1]{id};
    my $named = 0;
    for my $r (grep { $_->{answered} && $_->{id} ne $id && !$exclude{ $_->{id} } } @rows) {
      next unless join("\n", $r->{title}, $r->{reason}, @{ $r->{body} }) =~ /(?<![A-Za-z0-9._-])\Q$id\E(?![A-Za-z0-9_-]|\.[A-Za-z0-9])/;
      last if ++$named > 3;
      out("    named again in $r->{id} (answered ", when($r), ", recorded in $r->{where}): ",
        cut(flat(text($r->{words})), $words_max), "\n");
    }
  }
} elsif ($mode eq 'id') {
  my $want = $ENV{FM_ANSWERED_ID} // '';
  for my $r (grep { $_->{answered} && $_->{id} eq $want } @rows) {
    out("$r->{id} (answered ", when($r), ", recorded in $r->{where})\n");
    out('  question: ', flat(text($r->{title})), "\n");
    out("  asked as:\n", map({ "    $_\n" } split(/\n/, text($r->{reason})))) if $r->{reason} ne '';
    out("  his words:\n", map({ "    $_\n" } split(/\n/, text($r->{words}))));
  }
} elsif ($mode eq 'recent') {
  my $now = $ENV{FM_ANSWERED_NOW} // time;
  my $since = $now - 3600 * ($ENV{FM_ANSWERED_HOURS} // 24);
  my $max = $ENV{FM_ANSWERED_MAX_CHARS} // 1200;
  my $header = text($ENV{FM_ANSWERED_HEADER} // 'ANSWERED:');
  my @recent;
  for my $r (grep { $_->{answered} } @rows) {
    next unless $r->{at} =~ /^(\d{4})-(\d\d)-(\d\d)T(\d\d):(\d\d):(\d\d)Z$/;
    my $t = eval { timegm($6, $5, $4, $3, $2 - 1, $1) };
    next unless defined $t && $t >= $since && $t <= $now + 300;
    push @recent, [$t, $r];
  }
  exit 0 unless @recent;
  @recent = map { $_->[1] } sort { $b->[0] <=> $a->[0] } @recent;
  # Newest first; each line is its title and his words, the words cut to share
  # what room the section has, never below a readable floor. What still does
  # not fit is counted, oldest first, on one closing line.
  my $line_for = sub {
    my ($r, $words) = @_;
    my ($hm) = $r->{at} =~ /T(\d\d:\d\d)/;
    return "  $r->{id} ($hm UTC): " . cut(flat(text($r->{title})), 70) . ' - "'
      . ($words ? cut(flat(text($r->{words})), $words) : "") . "\"\n";
  };
  my $fits = sub {
    my ($count) = @_;
    my $room = $max - length($header) - 1;
    $room -= length(sprintf("  (%d older not shown: bin/fm-captain-hold.sh answered --recent)\n", scalar @recent)) if $count < @recent;
    my $fixed = 0;
    $fixed += length($line_for->($_, 0)) for @recent[0 .. $count - 1];
    my $each = int(($room - $fixed) / $count);
    return $each >= 60 ? $each : undef;
  };
  my ($count, $each) = (scalar @recent, undef);
  while ($count > 0 && !defined($each = $fits->($count))) { $count-- }
  exit 0 unless $count;
  $each = 400 if $each > 400;
  out($header, "\n");
  out($line_for->($_, $each)) for @recent[0 .. $count - 1];
  out(sprintf("  (%d older not shown: bin/fm-captain-hold.sh answered --recent)\n", @recent - $count)) if $count < @recent;
} else {
  print STDERR "unknown mode: $mode\n";
  exit 2;
}
PERL
}
