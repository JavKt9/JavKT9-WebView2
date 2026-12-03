package GCJavTitleCleanup;
use strict;
use warnings;
use Exporter 'import';
our @EXPORT_OK = qw(clean_alternative_title);
sub clean_alternative_title
{
    my ($title, $alternative) = @_;
    return $alternative if !defined($title) || ref($title);
    return $alternative if !defined($alternative) || ref($alternative);
    my ($code) = $title =~ /^\s*([A-Za-z]{2,10}[- ]?\d{2,7})\b/;
    return $alternative unless defined($code);
    my $clean = $alternative;
    my $changed = $clean =~ s/^\s*\Q$code\E(?:\s*[-:|]\s*|\s+)//i;
    return $alternative unless $changed;
    $clean =~ s/^\s+|\s+$//g;
    return length($clean) ? $clean : $alternative;
}
1;
