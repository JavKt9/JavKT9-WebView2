package GCJavPersonFavorites;
use strict;
use warnings;
use utf8;
use JSON::PP ();
use File::Basename qw(dirname);
use File::Path qw(make_path);
use File::Spec;
use File::Temp qw(tempfile);
use Fcntl qw(:flock);

# Favorites persistence shared by the GTK interface and local profile.
sub new {
    my ($class, %args) = @_;
    # Default to user-owned storage, never the Program Files installation tree.
    my $root = $ENV{LOCALAPPDATA} || $ENV{APPDATA};
    my $file = $args{file};
    if (!defined $file || !length $file) {
        die 'LOCALAPPDATA/APPDATA is required unless file is provided'
            unless defined $root && length $root;
        my $profile = $ENV{JAVKT9_PROFILE_DIR} || 'JavKT9';
        if ($^O =~ /cygwin/i && $root =~ m{\A[A-Za-z]:[\\/]}) {
            $root = Cygwin::win_to_posix_path($root);
        }
        $file = File::Spec->catfile($root, $profile, 'person-favorites.json');
    }
    return bless {file => $file}, $class;
}
sub _key {
    my ($name) = @_;
    return '' unless defined $name;
    $name =~ s/^\s+|\s+$//g;
    $name =~ s/\s+/ /g;
    return lc $name;
}
sub _kind {
    my ($kind) = @_;
    die 'invalid person kind' unless defined($kind) && ($kind eq 'actors' || $kind eq 'directors');
    return $kind;
}
# Keep the existing JSON format and the same per-profile lock. All writes
# use a temporary file on the same volume, including the recovery snapshot.
sub _read_raw {
    my ($file) = @_;
    open my $fh, '<:raw', $file or die "Cannot open favorites: $!";
    my $raw = '';
    while (1) {
        my $count = read($fh, my $chunk, 65536);
        die "Cannot read favorites: $!" unless defined $count;
        last unless $count;
        $raw .= $chunk;
    }
    close $fh or die "Cannot close favorites: $!";
    return $raw;
}
sub _decode {
    my ($raw) = @_;
    my $data = JSON::PP->new->utf8->decode($raw);
    die 'Invalid favorites file' unless ref($data) eq 'HASH'
        && defined($data->{version}) && !ref($data->{version})
        && $data->{version} eq '1'
        && ref($data->{actors}) eq 'HASH' && ref($data->{directors}) eq 'HASH';
    for my $kind (qw(actors directors)) {
        die 'Invalid favorite name' if grep { !defined($_) || ref($_) } values %{$data->{$kind}};
    }
    return $data;
}
sub _write_temp {
    my ($file, $raw, $template) = @_;
    my ($fh, $tmp) = tempfile($template, DIR => dirname($file), UNLINK => 0);
    my $ok = eval {
        binmode($fh, ':raw') or die "Cannot set favorites file mode: $!";
        print {$fh} $raw or die "Cannot write favorites: $!";
        close $fh or die "Cannot close favorites: $!";
        1;
    };
    if (!$ok) {
        my $error = $@ || 'Cannot write temporary favorites';
        close $fh if defined fileno($fh);
        unlink $tmp;
        die $error;
    }
    return $tmp;
}
sub _write_atomic {
    my ($file, $raw) = @_;
    my $tmp = _write_temp($file, $raw, 'person-favorites-tmp-XXXXXX');
    if (!rename($tmp, $file)) {
        my $error = $!;
        unlink $tmp;
        die "Cannot replace favorites: $error";
    }
}
sub _mirror_backup {
    my ($file, $raw) = @_;
    my $backup = $file.'.bak';
    # The caller supplies validated data. Avoid rewriting an identical
    # snapshot on every list/is_favorite call.
    return if -e $backup && _read_raw($backup) eq $raw;
    _write_atomic($backup, $raw);
}
sub _sync_backup {
    my ($file, $raw, $required) = @_;
    my $ok = eval { _mirror_backup($file, $raw); 1 };
    if (!$ok) {
        my $error = $@ || 'Unknown backup error';
        die "Cannot protect favorites before change: $error" if $required;
        warn "Favorites backup could not be updated: $error";
    }
}
sub _read {
    my ($self, $require_backup) = @_;
    my $file = $self->{file};
    my $backup = $file.'.bak';
    my $damaged;
    if (-e $file) {
        # An I/O error must not be treated as JSON corruption.
        my $raw = _read_raw($file);
        my $data = eval { _decode($raw) };
        if ($data) {
            # Also mirrors an existing/externally restored valid file.
            _sync_backup($file, $raw, $require_backup);
            return $data;
        }
        $damaged = $raw;
    }
    if (-e $backup) {
        my $raw = _read_raw($backup);
        my $data = eval { _decode($raw) };
        die 'Favorites backup is invalid; recovery cancelled, files preserved' unless $data;

        # Preserve the damaged bytes under a unique local filename before
        # replacing the primary. A failed archive or repair aborts recovery.
        if (defined $damaged) {
            _write_temp($file, $damaged, 'person-favorites-corrupt-XXXXXX');
        }
        _write_atomic($file, $raw);
        warn "Favorites recovered from validated local backup.\n";
        return $data;
    }
    die 'Favorites file is invalid and no backup exists; file preserved'
        if defined $damaged;
    return {version => 1, actors => {}, directors => {}};
}
sub _locked {
    my ($self, $cb) = @_;
    my $dir = dirname($self->{file}); make_path($dir) unless -d $dir;
    open my $lock, '>>', $self->{file}.'.lock' or die "Cannot lock favorites: $!";
    flock($lock, LOCK_EX) or die "Cannot acquire favorites lock: $!";
    my $result = $cb->();
    close $lock;
    return $result;
}
sub list {
    my ($self, $kind) = @_; _kind($kind);
    return $self->_locked(sub { my $d = $self->_read; return [sort {lc($a) cmp lc($b)} values %{$d->{$kind}}] });
}
sub is_favorite {
    my ($self, $kind, $name) = @_; _kind($kind);
    my $key = _key($name); return 0 unless length $key;
    return $self->_locked(sub {my $d = $self->_read; return exists $d->{$kind}{$key} ? 1 : 0});
}
sub set_favorite {
    my ($self, $kind, $name, $enabled) = @_; _kind($kind);
    my $key = _key($name); die 'empty person name' unless length $key;
    return $self->_locked(sub {
        my $d = $self->_read(1);
        if ($enabled) {my $display = $name; $display =~ s/^\s+|\s+$//g; $display =~ s/\s+/ /g; $d->{$kind}{$key} = $display}
        else {delete $d->{$kind}{$key}}
        my $file = $self->{file};
        my $raw = JSON::PP->new->utf8->canonical->pretty->encode($d);
        _write_atomic($file, $raw);
        # If the new snapshot cannot be written, the primary is already
        # committed and the previous valid backup remains for recovery.
        _sync_backup($file, $raw, 0);
        return $enabled ? 1 : 0;
    });
}
1;
