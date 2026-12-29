package GCJavDuplicateHints;

use strict;
use warnings;
use Scalar::Util qw(refaddr weaken);

# Same normalization as the existing duplicate detector.
sub normalize_code
{
    my ($code) = @_;
    return '' unless defined($code) && !ref($code);
    $code = uc($code);
    $code =~ s/[^A-Z0-9]//g;
    return $code;
}

# Return a small, deterministic, local-only list. Never change a catalog row.
sub find_matches
{
    my ($rows, $current, $query, $titleField, $idField) = @_;
    my $prefix = normalize_code($query);
    return [] unless length($prefix) >= 3 && ref($rows) eq 'ARRAY'
        && $titleField && $idField;
    my @matches;
    my $currentAddress = ref($current) eq 'HASH' ? refaddr($current) : 0;
    for my $idx (0..$#$rows)
    {
        my $row = $rows->[$idx];
        next unless ref($row) eq 'HASH' && refaddr($row) != $currentAddress
            && defined($row->{$idField}) && !ref($row->{$idField});
        my $code = normalize_code($row->{$titleField});
        next unless length($code) && index($code, $prefix) == 0;
        my $exact = $code eq $prefix ? 1 : 0;
        # Keep only the eight best matches, even when a common prefix
        # matches thousands of records in a large collection.
        if (@matches == 8)
        {
            my $last = $matches[-1];
            next if $exact < $last->{exact}
                || ($exact == $last->{exact} && $code ge $last->{code});
        }
        push @matches, {
            row => $row, id => $row->{$idField}, title => $row->{$titleField},
            code => $code, exact => $exact, index => $idx,
        };
        @matches = sort {
            $b->{exact} <=> $a->{exact} || $a->{code} cmp $b->{code}
                || $a->{index} <=> $b->{index}
        } @matches;
        pop @matches if @matches > 8;
    }
    return \@matches;
}

# Gtk3 is already loaded by the form. Keep the matcher testable without GTK.
sub attach
{
    my ($class, $entry, $panel) = @_;
    my $window = $panel->{parent};
    return undef unless $window && $entry->isa('Gtk3::Entry');
    my $model = Gtk3::ListStore->new('Glib::String', 'Glib::Int');
    my $completion = Gtk3::EntryCompletion->new;
    $completion->set_model($model);
    $completion->set_text_column(0);
    # The bounded model already contains normalized matches; do not ask GTK
    # to compare its case-folded raw text against the display labels again.
    $completion->set_match_func(sub { 1 }, undef);
    $completion->set_minimum_key_length(3);
    $completion->set_inline_completion(0);
    $completion->set_inline_selection(0);
    $completion->set_popup_single_match(1);
    $completion->set_popup_completion(1);

    my $self = bless {
        entry => $entry, panel => $panel, window => $window, model => $model,
        matches => [], generation => 0, opening => 0, programmatic => 0,
    }, $class;
    weaken($self->{entry});
    weaken($self->{panel});
    weaken($self->{window});

    # Connect before attaching completion so the model is ready when GTK
    # schedules its normal completion popup on the same changed signal.
    $entry->signal_connect('changed' => sub {
        if ($self->{programmatic}) { $self->clear; return }
        eval { $self->refresh; 1 } or do {
            warn "JavKT9 duplicate hints: $@";
            eval { $self->clear };
        };
    });
    $completion->signal_connect('match-selected' => sub {
        my ($completion, $store, $iter) = @_;
        eval {
            my ($index) = $store->get($iter, 1);
            $self->choose($index);
            1;
        } or do {
            $self->{opening} = 0;
            warn "JavKT9 duplicate hints selection: $@";
        };
        # Always stop GTK's default insertion of the display label.
        return 1;
    });
    $entry->signal_connect('destroy' => sub {
        $self->{generation}++;
        $self->{matches} = [];
        delete @{$self}{qw(source query entry model)};
    });
    $entry->set_completion($completion);
    return $self;
}

sub clear
{
    my ($self) = @_;
    $self->{generation}++;
    $self->{matches} = [];
    delete @{$self}{qw(source query)};
    $self->{model}->clear if $self->{model};
    if (my $entry = $self->{entry})
    {
        # A theme or old GTK binding without the optional icon must not
        # interfere with the completion list or with normal form editing.
        eval {
            $entry->set_icon_from_icon_name('secondary', undef);
            $entry->set_icon_tooltip_text('secondary', undef);
        };
    }
}

sub refresh
{
    my ($self) = @_;
    $self->clear;
    my ($entry, $panel, $window) = @{$self}{qw(entry panel window)};
    return unless $entry && $panel && $window && !$self->{opening}
        && $entry->has_focus && $window->{panel}
        && refaddr($panel) == refaddr($window->{panel});
    my $query = $entry->get_text;
    return unless length(normalize_code($query)) >= 3;
    my $row = $window->_gcjavCurrentSavedSearchRow or return;
    my $fields = $window->{model}->{commonFields};
    my $matches = find_matches($window->{items}->{itemArray}, $row, $query,
                               $fields->{title}, $fields->{id});
    return unless @$matches;
    $self->{query} = $query;
    $self->{source} = $row;
    $self->{matches} = $matches;
    for my $i (0..$#$matches)
    {
        my $match = $matches->[$i];
        my $label = $match->{title} . ($match->{exact} ? '  (Ya existe)' : '  (Ver existente)');
        my $iter = $self->{model}->append;
        $self->{model}->set($iter, 0, $label, 1, $i);
    }
    if ($matches->[0]->{exact})
    {
        eval {
            $entry->set_icon_from_icon_name('secondary', 'dialog-warning');
            $entry->set_icon_tooltip_text('secondary', 'Esta pelicula ya existe en tu coleccion.');
        };
    }
}

sub choose
{
    my ($self, $index) = @_;
    return unless defined($index) && $index =~ /^\d+$/ && !$self->{opening};
    my $match = $self->{matches}->[$index] or return;
    my ($generation, $query, $source) = @{$self}{qw(generation query source)};
    $self->{opening} = 1;
    # Do not mutate an entry/model while GTK is processing its completion.
    # On the next idle event revalidate the exact row, query and collection.
    Glib::Idle->add(sub {
        eval {
            my ($entry, $panel, $window) = @{$self}{qw(entry panel window)};
            if ($entry && $panel && $window && $self->{generation} == $generation
                && defined($query) && $entry->get_text eq $query)
            {
                $window->_gcjavOpenDuplicateHint($panel, $source, $query, $match);
            }
            1;
        } or warn "JavKT9 duplicate hints navigation: $@";
        $self->{opening} = 0;
        eval { $self->clear } if $self->{generation} == $generation;
        return 0;
    });
}

1;
