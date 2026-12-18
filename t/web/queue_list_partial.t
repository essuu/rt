use strict;
use warnings;

use RT::Test tests => undef, config => 'Set($QueueListShowPartialQueues, 1);';
use URI::Escape qw(uri_escape);

my $full    = RT::Test->load_or_create_queue( Name => 'Full Queue' );
my $partial = RT::Test->load_or_create_queue( Name => 'Partial Queue' );
my $empty   = RT::Test->load_or_create_queue( Name => 'Empty Partial Queue' );
my $unseen  = RT::Test->load_or_create_queue( Name => 'Unseen Queue' );

my $user = RT::Test->load_or_create_user(
    Name         => 'partial',
    Password     => 'password',
    EmailAddress => 'partial@example.com',
);
ok( $user && $user->id, 'created user' );
RT::Test->load_or_create_user( Name => 'other', EmailAddress => 'other@example.com' );

ok(
    RT::Test->set_rights(
        { Principal => $user,       Right => [qw(SeeQueue ShowTicket)], Object => $full },
        { Principal => $user,       Right => ['SeeQueue'],              Object => $partial },
        { Principal => $user,       Right => ['SeeQueue'],              Object => $empty },
        { Principal => 'Requestor', Right => ['ShowTicket'],            Object => $partial },
        { Principal => 'Requestor', Right => ['ShowTicket'],            Object => $empty },
        { Principal => 'Requestor', Right => ['ShowTicket'],            Object => $unseen },
    ),
    'set rights'
);

RT::Test->create_tickets(
    {},
    { Queue => $full->id,    Subject => 'full new 1',    Status => 'new' },
    { Queue => $full->id,    Subject => 'full new 2',    Status => 'new' },
    { Queue => $full->id,    Subject => 'full open',     Status => 'open' },
    { Queue => $partial->id, Subject => 'mine new',      Status => 'new',  Requestor => 'partial@example.com' },
    { Queue => $partial->id, Subject => 'mine open',     Status => 'open', Requestor => 'partial@example.com' },
    { Queue => $partial->id, Subject => 'theirs new 1',  Status => 'new',  Requestor => 'other@example.com' },
    { Queue => $partial->id, Subject => 'theirs new 2',  Status => 'new',  Requestor => 'other@example.com' },
    { Queue => $partial->id, Subject => 'theirs open',   Status => 'open', Requestor => 'other@example.com' },
    { Queue => $empty->id,   Subject => 'theirs empty',  Status => 'new',  Requestor => 'other@example.com' },
    { Queue => $unseen->id,  Subject => 'mine unseen',   Status => 'new',  Requestor => 'partial@example.com' },
);

my ( $baseurl, $root ) = RT::Test->started_ok;
ok( $root->login, 'logged in as root' );

my $m = RT::Test::Web->new;
ok( $m->login( 'partial', 'password' ), 'logged in as partial' );

my $note = 'Only the tickets you can see are counted in marked queues';

diag('Partial queues are listed with the user\'s own counts');
{
    my $rows = queue_rows($m);

    ok( $rows->{'Full Queue'}, 'full queue listed' );
    is( $rows->{'Full Queue'}{partial}, 0,   'full queue not marked' );
    is( $rows->{'Full Queue'}{new},     '2', 'full queue: all new tickets counted' );
    is( $rows->{'Full Queue'}{open},    '1', 'full queue: all open tickets counted' );

    ok( $rows->{'Partial Queue'}, 'partial queue listed' );
    is( $rows->{'Partial Queue'}{partial}, 1,   'partial queue marked' );
    is( $rows->{'Partial Queue'}{new},     '1', 'partial queue: only own new ticket counted' );
    is( $rows->{'Partial Queue'}{open},    '1', 'partial queue: only own open ticket counted' );

    ok( $rows->{'Empty Partial Queue'}, 'partial queue with no visible tickets listed' );
    is( $rows->{'Empty Partial Queue'}{partial}, 1,   'empty partial queue marked' );
    is( $rows->{'Empty Partial Queue'}{new},     '-', 'empty partial queue shows a dash' );

    ok( !$rows->{'Unseen Queue'}, 'queue without SeeQueue not listed' );
    $m->content_contains( $note, 'note shown below the list' );
}

diag('Whole-queue counts are unchanged for a user who can see every ticket');
{
    my $rows = queue_rows($root);
    is( $rows->{'Partial Queue'}{partial}, 0,   'not marked for root' );
    is( $rows->{'Partial Queue'}{new},     '3', 'root sees all new tickets counted' );
    is( $rows->{'Partial Queue'}{open},    '2', 'root sees all open tickets counted' );
    $root->content_lacks( $note, 'no note for root' );
}

diag('The queue link finds the same tickets that were counted');
{
    $m->get_ok( '/Search/Results.html?Query=' . uri_escape(qq{Queue = 'Partial Queue' AND Status = '__Active__'}) );
    $m->content_contains( 'mine new',  'own new ticket found' );
    $m->content_contains( 'mine open', 'own open ticket found' );
    $m->content_lacks( 'theirs new 1', 'other ticket not found' );
}

diag('Revoking the role right refreshes the cached list');
{
    my $role = RT::Group->new( RT->SystemUser );
    $role->LoadRoleGroup( Object => $empty, Name => 'Requestor' );
    my ( $ok, $msg ) = $role->PrincipalObj->RevokeRight( Object => $empty, Right => 'ShowTicket' );
    ok( $ok, "revoked ShowTicket from Requestor on Empty Partial Queue: $msg" );

    my $rows = queue_rows($m);
    ok( !$rows->{'Empty Partial Queue'}, 'queue no longer listed' );
    ok( $rows->{'Partial Queue'},        'other partial queue still listed' );
}

diag('Partial queues can be hidden in the Queue list preferences');
{
    $m->get_ok('/Prefs/QueueList.html');
    $m->form_name('Preferences');
    ok( $m->current_form->find_input('Want-Partial Queue'), 'partial queue offered in preferences' );
    $m->untick( 'Want-Partial Queue', 1 );
    $m->click_button( name => 'Save' );
    $m->content_contains( 'Preferences saved', 'preferences saved' );

    my $rows = queue_rows($m);
    ok( !$rows->{'Partial Queue'}, 'hidden partial queue not listed' );
    ok( $rows->{'Full Queue'},     'full queue still listed' );
    $m->content_lacks( $note, 'no note with no partial queues listed' );

    $m->get_ok('/Prefs/QueueList.html');
    $m->form_name('Preferences');
    $m->tick( 'Want-Partial Queue', 1 );
    $m->click_button( name => 'Save' );
    ok( queue_rows($m)->{'Partial Queue'}, 'partial queue listed again' );
}

diag('Nothing changes with the option off');
{
    RT::Test->set_config( 'QueueListShowPartialQueues', 0 );

    my $rows = queue_rows($m);
    ok( $rows->{'Full Queue'},     'full queue listed' );
    ok( !$rows->{'Partial Queue'}, 'partial queue not listed' );
    $m->content_lacks( $note, 'no note' );

    $m->get_ok('/Prefs/QueueList.html');
    $m->form_name('Preferences');
    ok( !$m->current_form->find_input('Want-Partial Queue'), 'partial queue not offered in preferences' );
}

# Returns { queue name => { partial => 0|1, status => count text, ... } }
# for every queue in the "Queue list by lifecycle" component.
sub queue_rows {
    my $mech = shift;
    $mech->get_ok( '/Views/Component/QueueList?From=/index.html', 'fetched queue list' );

    my %rows;
    for my $table ( $mech->dom->find('table.queue-summary')->each ) {
        my @statuses = map { trim( $_->all_text ) } $table->find('thead th')->each;
        shift @statuses;    # the queue name column
        for my $tr ( $table->find('tbody tr')->each ) {
            my @cells     = $tr->find('td')->each;
            my $name_cell = shift @cells;
            $rows{ trim( $name_cell->at('a')->all_text ) } = {
                partial => $name_cell->at('span.queue-summary-partial') ? 1 : 0,
                map { $statuses[$_] => trim( $cells[$_]->all_text ) } 0 .. $#cells,
            };
        }
    }
    return \%rows;
}

sub trim {
    my $text = shift // '';
    $text =~ s/^\s+|\s+$//g;
    return $text;
}

done_testing;
