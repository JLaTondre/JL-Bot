package mybot;

use strict;
use warnings;

use Carp;
use MediaWiki::API;

#
# Settings
#

my $_allnamespaces = "-1|-2|0|1|10|100|101|108|109|11|12|13|14|15|2|3|4|5|6|7|8|9|";
my $_retry503Delay = 10;
my $_retry429Delay = 60;
my %_httpStatusText = (
    429 => '429 Too Many Requests',
    503 => '503 Service Unavailable',
);

#
# Internal Subroutines
#

sub _loaduser {

    # This subroutine loads the user info for the bot.  It is passed the name of
    # the config file and returns the username and password.

    my $file = shift;

    open FILE, $file
        or croak "\nMyBot: Could not open user info file ($file)!\n  --> $!";

    my $username;
    my $password;

    while (<FILE>) {
        chomp;
        $username = (split /\s+=\s+/)[1] if (/^USERNAME/);
        $password = (split /\s+=\s+/)[1] if (/^PASSWORD/);
    }

    close $file;

    return $username, $password;
}

sub _errorMessage {

    # This subroutine returns the latest API error message.

    my $self = shift;

    my $code    = $self->{bot}->{error}->{code};
    my $details = $self->{bot}->{error}->{details};

    $code    = "" unless (defined $code);
    $details = "" unless (defined $details);

    return "$code: $details";
}

sub _isHttpError {

    # This subroutine determines whether the latest API failure was a given HTTP error code.

    my $self = shift;
    my $code = shift;

    my $response = $self->{bot}->{response};
    if ($response and $response->can("code") and ($response->code == $code)) {
        return 1;
    }

    my $details = $self->{bot}->{error}->{details};
    if (defined $details and ($details =~ /\b$code\b/)) {
        return 1;
    }

    return 0;
}

sub _callWithHttpRetry {

    # This subroutine retries a failed Wikipedia API call once when the failure
    # matches the given HTTP error code.  The caller supplies the code, the delay
    # in seconds, and the call as a code reference.

    my $self     = shift;
    my $function = shift;
    my $code     = shift;
    my $delay    = shift;
    my $call     = shift;

    my $status = $_httpStatusText{$code} // $code;

    delete $self->{bot}->{response};
    my $result = $call->();

    return $result if ($result);
    return if (not _isHttpError($self, $code));

    carp "\nWARNING: $function: Wikipedia API returned $status; waiting $delay seconds before retrying.\n";
    sleep $delay;

    delete $self->{bot}->{response};
    $result = $call->();

    return $result if ($result);

    croak "\nFATAL: $function: Wikipedia API call failed after retrying $status: " . _errorMessage($self);
}

sub _api {

    # This subroutine executes an API call.  It is passed the calling function
    # and the parameters of the call and returns the results.

    my $self     = shift;
    my $function = shift;
    my $config   = shift;

    my $results;          # results of API call
    my $attempts = 0;     # number of times API called
    my $error    = 1;     # whether error returned

    while (($attempts < $self->{settings}->{retries}) and ($error)) {

        $attempts++;
        $error = 0;

        $results = _callWithHttpRetry($self, $function, 503, $_retry503Delay, sub { return $self->{bot}->api( $config ); } )
        or $error = 1;

        sleep $self->{settings}->{delay} if ($error);

    }

    if ($error) {
        croak "\n$function: " . _errorMessage($self);
    }

    return $results;
}

sub _list {

    # This subroutine executes a list call.  It is passed the calling function
    # and the parameters of the call and returns the results.

    my $self     = shift;
    my $function = shift;
    my $config   = shift;

    my $results;          # results of API call
    my $attempts = 0;     # number of times API called
    my $error    = 1;     # whether error returned

    $config->{'rawcontinue'} = 1;

    while (($attempts < $self->{settings}->{retries}) and ($error)) {

        $attempts++;
        $error = 0;

        $results = _callWithHttpRetry($self, $function, 503, $_retry503Delay, sub { return $self->{bot}->list( $config ); } )
        or $error = 1;

        sleep $self->{settings}->{delay} if ($error);

    }

    if ($error) {
        croak "\n$function: " . _errorMessage($self);
    }

    return $results;
}

#
# External Subroutines
#

sub new {

    # This subroutine creates a new MyBot object.  It needs to be passed the
    # location of the user config file.  It optionally can be passed a lang
    # and a flag indicating don't login.

    my $class    = shift;
    my $userinfo = shift;
    my $lang     = shift;
    my $nologin  = shift;

    my $self = bless {}, $class;

    unless ($userinfo) {
        croak "\nMyBot->new: User configuration file not specified!";
    }

    $lang = 'en' unless ($lang);

    my $bot = MediaWiki::API->new( {
        api_url => "https://$lang.wikipedia.org/w/api.php",
        max_lag => 5,
        max_lag_retries => -1,
        no_proxy => 1,
    } );

    $self->{bot} = $bot;

    unless ($nologin) {
        my ($username, $password) = _loaduser($userinfo);

        my $result = _callWithHttpRetry($self, "MyBot->new", 429, $_retry429Delay, sub { return $bot->login( {lgname => $username, lgpassword => $password} ); });
        croak "\nMyBot->new: " . $bot->{error}->{code} . ': ' . $bot->{error}->{details} unless $result;
    }

    $self->{settings}->{retries} = 10;
    $self->{settings}->{delay}   = 5;

    $self->{'bot'}->{'ua'}->{'def_headers'}->{'user-agent'} = 'JL-Bot/0.0 (https://en.wikipedia.org/wiki/User_talk:JL-Bot) ' . $self->{bot}->{ua}->{def_headers}->{'user-agent'};

    return $self;
}

sub getNamespaces {

    # This subroutine gets the namespaces & their values.  It returns a hash
    # containing the namespace number and name.

    my $self = shift;

    my $results = _api($self, "MyBot->getNamespaces", {
        action => 'query',
        meta   => 'siteinfo',
        siprop => 'namespaces',
    } );

    my $namespaces;

    for my $number ( keys %{ $results->{query}->{namespaces} } ) {

        my $canonical = $results->{query}->{namespaces}->{$number}->{'*'};
        $canonical = "Main" if ($number eq 0);

        $namespaces->{$canonical} = $number;

    }

    return $namespaces;
}

sub getCategoryMembers {

    # This subroutine gets the members of a category.  It is passed the category to be
    # processed and an optional namespace filter.

    my $self       = shift;
    my $category   = shift;
    my $namespaces = shift;

    unless ($category) {
        croak "\nMyBot->getCategoryMembers: Category not specified!";
    }

    unless ($namespaces) {
        $namespaces = '0';
    }

    if ($namespaces eq "ALL") {
        $namespaces = $_allnamespaces;
    }

    my $results = _list($self, "MyBot->getCategoryMembers", {
        action      => 'query',
        list        => 'categorymembers',
        cmtitle     => $category,
        cmnamespace => $namespaces,
        cmlimit     => 'max'
    } );

    my $members;

    for my $result ( @$results ) {
        $members->{ $result->{title} } = 1;
    }

    return $members;
}

sub getCategoryMembersWithRevId {

    # This subroutine gets the members of a category along with the page revision id.
    # It is passed the category to be processed and an optional namespace filter.

    my $self       = shift;
    my $category   = shift;
    my $namespaces = shift;

    unless ($category) {
        croak "\nMyBot->getCategoryMembersWithRevId: Category not specified!";
    }

    unless ($namespaces) {
        $namespaces = '0';
    }

    if ($namespaces eq "ALL") {
        $namespaces = $_allnamespaces;
    }

    my $members;
    my $continue = 0;

    do {

        my $options = {
            action       => 'query',
            generator    => 'categorymembers',
            gcmtitle     => $category,
            gcmnamespace => $namespaces,
            gcmlimit     => 'max',
            prop         => 'info'
        };

        if ($continue) {
            $options->{gcmcontinue} = $continue;
        }

        my $results = _api($self, "MyBot->getCategoryMembersWithRevId", $options);

        if (exists $results->{'query'}->{'pages'}) {
            for my $result (keys %{$results->{'query'}->{'pages'}} ) {
                my $title = $results->{'query'}->{'pages'}->{$result}->{title};
                my $revid = $results->{'query'}->{'pages'}->{$result}->{lastrevid};
                $members->{ $title } = $revid;
            }
        }

        if (exists $results->{'continue'}->{'gcmcontinue'}) {
            $continue = $results->{'continue'}->{'gcmcontinue'};
        }
        else {
            $continue = 0;
        }

    } while ($continue);

    return $members;
}

sub getBacklinks {

    # This subroutine gets the backlinks to a page.  It is passed the page to
    # process and two optional arguments: a binary flag for including backlinks
    # via redirects and a namespace filter.

    my $self       = shift;
    my $page       = shift;
    my $redirects  = shift;
    my $namespaces = shift;

    unless ($page) {
        croak "\nMyBot->getBacklinks: Page not specified!";
    }

    if ( ($redirects) and ($redirects ne 1) ) {
        croak "\nMyBot->getBacklinks: redirect option must be 0 or 1!";
    }

    unless ($namespaces) {
        $namespaces = '0';
    }

    if ($namespaces eq "ALL") {
        $namespaces = $_allnamespaces;
    }

    my $options = {
        action      => 'query',
        list        => 'backlinks',
        bltitle     => $page,
        blnamespace => $namespaces,
        bllimit     => 'max'
    };

    # MediaWiki boolean parameters are true whenever present, even with value 0.
    $options->{blredirect} = 1 if ($redirects);

    my $results = _list($self, "MyBot->getBacklinks", $options);

    my $backlinks = {};

    for my $result ( @$results ) {

        $backlinks->{ $result->{title} } = 1 if (not exists $result->{redirect});

        if ($redirects and exists $result->{redirlinks}) {
            for my $redirlinks ( @{$result->{redirlinks}} ) {
                $backlinks->{ $redirlinks->{title} } = 1;
            }
        }

    }

    return $backlinks;
}

sub getText {

    # This subroutine gets the text, timestamp, & revision of a page.  It is passed the
    # page to get.

    my $self = shift;
    my $page = shift;

    unless ($page) {
        croak "\nMyBot->getText: Page not specified!";
    }

    my $result    = $self->{bot}->get_page( { title => $page } );
    my $text      = $result->{'*'};
    my $timestamp = $result->{'timestamp'};
    my $revision  = $result->{'revid'};

    # The following used to be a while, but that would cause an infinite loop on valid
    # empty pages. Not sure why we had the loop so will change to one extra read in case
    # there was a valid reason we could get no text when there should be.

    if ( (not exists $result->{'missing'}) and (not $text) ) {

        # repeat attempt

        $result    = $self->{bot}->get_page( { title => $page } );
        $text      = $result->{'*'};
        $timestamp = $result->{'timestamp'};

    }

    return $text, $timestamp, $revision;
}

sub getPageDetails {

    # Retrieve resolved content and page status together, including disambiguation
    # pageprops (which also work when the marking template is transcluded).

    my ($self, $page) = @_;
    croak "\nMyBot->getPageDetails: Page not specified!" unless ($page);
    my $results = _api($self, 'MyBot->getPageDetails', {
        action => 'query', titles => $page, redirects => 1,
        prop => 'revisions|pageprops', ppprop => 'disambiguation',
        rvprop => 'content', rvslots => 'main',
    });
    my ($record) = values %{$results->{query}->{pages} // {}};
    croak "\nMyBot->getPageDetails: No page returned for $page"
        unless ($record);
    croak "\nMyBot->getPageDetails: Unavailable content for $page"
        unless (exists $record->{missing} or exists $record->{invalid}
            or defined $record->{revisions}->[0]->{slots}->{main}->{'*'});
    return {
        title => $record->{title},
        text => $record->{revisions}->[0]->{slots}->{main}->{'*'},
        missing => exists $record->{missing} || exists $record->{invalid},
        disambiguation => exists $record->{pageprops}->{disambiguation},
    };
}

sub saveText {

    # This subroutine saves the new text of a page.  It is passed the page name,
    # the new text, the edit summary, a flag for minor edit, the timestamp for
    # when the page was edited, and a flag for a bot edit.

    my $self      = shift;
    my $page      = shift;
    my $timestamp = shift;
    my $text      = shift;
    my $summary   = shift;
    my $minor     = shift;
    my $isBot     = shift;

    unless ($page) {
        croak "\nMyBot->saveText: Page not specified!";
    }

    #unless ($timestamp) {                                    # no TS for new pages
    #  croak "\nMyBot->saveText: Timestamp not specified!";
    #}

    unless ($text) {
        croak "\nMyBot->saveText: Text not specified!";
    }

    unless ($summary) {
        croak "\nMyBot->saveText: Edit summary not specified!";
    }

    unless ( ($minor eq "Minor") or ($minor eq "NotMinor") ) {
        croak "\nMyBot->saveText: Minor flag needs to be 'Minor' or 'NotMinor'!";
    }

    unless ( ($isBot eq "Bot") or ($isBot eq "NotBot") ) {
        croak "\nMyBot->saveText: Bot flag needs to be 'Bot' or 'NotBot'!";
    }

    # force cached edit token to be cleared as token eventually expires in long run
    # token used to be under "edit"; it is now under "csrf".
    delete $self->{bot}->{config}->{tokens}->{edit} if (exists $self->{bot}->{config}->{tokens}->{edit});
    delete $self->{bot}->{config}->{tokens}->{csrf} if (exists $self->{bot}->{config}->{tokens}->{csrf});

    # create edit parameters and save page

    my $parameters = {
        action        => 'edit',
        title         => $page,
        text          => $text,
        summary       => $summary,
        basetimestamp => $timestamp,
    };

    $parameters->{minor} = 1 if ($minor eq "Minor");
    $parameters->{bot}   = 1 if ($isBot eq "Bot");

    my $result = _callWithHttpRetry($self, "MyBot->saveText", 503, $_retry503Delay, sub { return $self->{bot}->edit( $parameters ); } );

    unless ($result) {
        croak "\nMyBot->saveText: " . _errorMessage($self);
    }
}

sub getTimestamp {

    # This subroutine gets the timestamp (last edit time) of a page.  It is
    # passed the page to check.

    my $self = shift;
    my $page = shift;

    unless ($page) {
        croak "\nMyBot->getTimestamp: Page not specified!";
    }

    my ($text, $timestamp) = getText($self, $page);

    $timestamp =~ /^(\d\d\d\d-\d\d-\d\d)T(\d\d:\d\d:\d\d)Z$/;
    my $date = $1;
    my $time = $2;

    croak "\nMyBot: Unable to parse timestamp ($timestamp)!" unless ($date and $time);

    return $date, $time
}

sub getTransclusions {

    # This subroutine gets the transclusions of a page.  It is passed the page to
    # process and a namespace filter.

    my $self       = shift;
    my $page       = shift;
    my $namespaces = shift;

    unless ($page) {
        croak "\nMyBot->getTransclusions: Page not specified!";
    }

    unless ($namespaces) {
        $namespaces = '0';
    }

    if ($namespaces eq "ALL") {
        $namespaces = $_allnamespaces;
    }

    # also process redirects if this is a template

    my $retrieve;

    if ($page =~ /^Template:/) {
        $retrieve = $self->getRedirects($page, 10);
    }

    $retrieve->{$page} = 1;

    # retrieve transclusions

    my $embedded;

    for my $transcluded (sort keys %$retrieve) {

        my $results = _list($self, "MyBot->getTransclusions", {
            action      => 'query',
            list        => 'embeddedin',
            eititle     => $transcluded,
            einamespace => $namespaces,
            eilimit     => 'max'
        } );

        for my $result ( @$results ) {
            $embedded->{ $result->{title} } = 1;
        }

    }

    return $embedded;
}

sub getTransclusionsWithRevId {

    # This subroutine gets the transclusions of a page along with the page revision id.
    # It is passed the page to be processed and an optional namespace filter.

    my $self       = shift;
    my $page       = shift;
    my $namespaces = shift;

    unless ($page) {
        croak "\nMyBot->getTransclusionsWithRevId: Page not specified!";
    }

    unless ($namespaces) {
        $namespaces = '0';
    }

    if ($namespaces eq "ALL") {
        $namespaces = $_allnamespaces;
    }

    # also process redirects if this is a template

    my $retrieve;

    if ($page =~ /^Template:/) {
        $retrieve = $self->getRedirects($page, 10);
    }

    $retrieve->{$page} = 1;

    # retrieve transclusions

    my $embedded;
    my $continue = 0;

    for my $transcluded (sort keys %$retrieve) {

        do {

            my $options = {
                action       => 'query',
                generator    => 'embeddedin',
                geititle     => $transcluded,
                geinamespace => $namespaces,
                geilimit     => 'max',
                prop         => 'info'
            };

            if ($continue) {
                $options->{geicontinue} = $continue;
            }

            my $results = _api($self, "MyBot->getTransclusionsWithRevId", $options);

            if (exists $results->{'query'}->{'pages'}) {
                for my $result (keys %{$results->{'query'}->{'pages'}} ) {
                    my $title = $results->{'query'}->{'pages'}->{$result}->{title};
                    my $revid = $results->{'query'}->{'pages'}->{$result}->{lastrevid};
                    $embedded->{ $title } = $revid;
                }
            }

            if (exists $results->{'continue'}->{'geicontinue'}) {
                $continue = $results->{'continue'}->{'geicontinue'};
            }
            else {
                $continue = 0;
            }

        } while ($continue);

    }

    return $embedded;
}

sub purgePage {

    # This subroutine purges a page.  It is passed the page to purge.

    my $self       = shift;
    my $page       = shift;

    unless ($page) {
        croak "\nMyBot->purgePage: Page not specified!";
    }

    _api($self, "MyBot->purgePage", {
        action  => 'purge',
        titles  => $page,
    } );

    return;
}

sub getPageLinks {

    # This subroutine gets all links on a page.  It is passed the page to process
    # and a namespace filter.

    my $self       = shift;
    my $page       = shift;
    my $namespaces = shift;

    unless ($page) {
        croak "\nMyBot->getPageLinks: Page not specified!";
    }

    unless ($namespaces) {
        $namespaces = '0';
    }

    if ($namespaces eq "ALL") {
        $namespaces = $_allnamespaces;
    }

    my $results = _api($self, "MyBot->getPageLinks", {
        action  => 'query',
        prop    => 'links',
        titles  => $page,
        pllimit => 'max'
    } );

    my ($id, $data) = %{$results->{query}->{pages}};

    my $links;    # hard ref

    for my $link ( @{ $data->{links} } ) {
        $links->{ $link->{title} } = 1;
    }

    return $links;
}

sub getHistory {

    # This subroutine gets information on the last edit of a page.  It is passed
    # the page to get.

    my $self = shift;
    my $page = shift;

    unless ($page) {
        croak "\nMyBot->getHistory: Page not specified!";
    }

    my $result = $self->{bot}->get_page( { title => $page } );

    my $text      = $result->{'*'};
    my $user      = $result->{'user'};
    my $timestamp = $result->{'timestamp'};

    if ( (not exists $result->{'missing'}) and (not $text) ) {
        use Data::Dumper;
        croak "\nMyBot->getHistory: Unknown result for $page\n" . Dumper ($result);
    }

    return $user, $timestamp;
}

sub getRedirects {

    # This subroutine gets all redirects to a page.  It is passed the page to
    # process and a namespace filter.

    my $self       = shift;
    my $page       = shift;
    my $namespaces = shift;

    unless ($page) {
        croak "\nMyBot->getRedirects: Page not specified!";
    }

    unless ($namespaces) {
        $namespaces = '0';
    }

    if ($namespaces eq "ALL") {
        $namespaces = $_allnamespaces;
    }

    my $options = {
        action      => 'query',
        prop        => 'redirects',
        titles      => $page,
        rdnamespace => $namespaces,
        rdprop      => 'title',
        rdlimit     => 'max'
    };

    $options->{rdnamespace} = '*' if ($namespaces eq $_allnamespaces);

    my $redirects = {};

    while (1) {
        my $results = _api($self, "MyBot->getRedirects", $options);

        for my $data (values %{$results->{query}->{pages} || {}}) {
            for my $redirect (@{$data->{redirects} || []}) {
                $redirects->{$redirect->{title}} = 1;
            }
        }

        last unless ($results->{continue});
        $options = { %$options, %{$results->{continue}} };
    }

    return $redirects;
}

sub getExternalLinks {

    # This subroutine gets external links.  It is passed the base url to process
    # and a namespace filter.

    my $self       = shift;
    my $baseurl    = shift;
    my $namespaces = shift;

    unless ($baseurl) {
        croak "\nMyBot->getExternalLinks: URL not specified!";
    }

    unless ($namespaces) {
        $namespaces = '0';
    }

    if ($namespaces eq "ALL") {
        $namespaces = $_allnamespaces;
    }

    my $results = _list($self, "MyBot->getExternalLinks", {
        action        => 'query',
        list          => 'exturlusage',
        euquery       => $baseurl,
        eunamespace   => $namespaces,
        eulimit       => 'max'
    } );

    my $external;

    for my $result ( @$results ) {
        $external->{ $result->{url} }->{ $result->{title} } = 1;
    }

    return $external;
}

sub getDefaultSort {

    # This subroutine gets the defaultsort for a page  It is passed the page to
    # process.

    my $self = shift;
    my $page = shift;

    unless ($page) {
        croak "\nMyBot->getDefaultSort: Page not specified!";
    }

    my $results = _api($self, "MyBot->getDefaultSort", {
        action  => 'query',
        prop    => 'pageprops',
        titles  => $page,
        ppprop  => 'defaultsort',
    } );

    my $id = ( keys %{ $results->{query}->{pages} } )[0];

    if (exists $results->{query}->{pages}->{$id}->{pageprops}->{defaultsort}) {
        return $results->{query}->{pages}->{$id}->{pageprops}->{defaultsort};
    }

    # defaultsort not set so use page name

    return $page;
}

sub checkTitle {

    # This subroutine checks a page to see if it is a redirect, missing,
    # interwiki, or invalid.

    my $self = shift;
    my $page = shift;

    unless ($page) {
        croak "\nMyBot->getTarget: Page not specified!";
    }

    my $results = _api($self, "MyBot->getTarget", {
        action    => 'query',
        redirects => 1,
        titles    => $page
    } );

    if ($results->{query}->{redirects}) {
        return "REDIRECT: @{$results->{query}->{redirects}}[0]->{to}";
    }

    if ($results->{query}->{interwiki}) {
        return 'INTERWIKI';
    }

    my $key = ( keys %{ $results->{query}->{pages} } )[0];

    if (exists $results->{query}->{pages}->{$key}->{missing}) {
        return 'MISSING';
    }

    if (exists $results->{query}->{pages}->{$key}->{invalid}) {
        return 'INVALID';
    }

    return 'EXISTING';
}

sub getStatistics {

    # This subroutine gets statistics (currently, only article count is
    # returned).

    my $self = shift;

    my $results = _api($self, "MyBot->getStatistics", {
        action => 'query',
        meta   => 'siteinfo',
        siprop => 'statistics',
    } );

    return $results->{query}->{statistics}->{articles};
}

1;
