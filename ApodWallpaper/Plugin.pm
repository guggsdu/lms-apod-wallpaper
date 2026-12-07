package Plugins::ApodWallpaper::Plugin;

# NASA Astronomy Picture of the Day as clock wallpaper on
# Squeezebox Touch, Radio and Controller.
#
# At configurable times the plugin fetches a new picture, optionally has the
# title translated by a local language model (Ollama), scales the picture for
# the devices and serves everything under /apodwallpaper/. The "ApodWallpaper"
# applet on the devices (available through the device's Applet Installer)
# fetches it from there and does cropping, dimming and the caption itself.

use strict;
use utf8;
use base qw(Slim::Plugin::Base);

use Digest::SHA qw(sha1_hex);
use Encode qw(decode);
use File::Basename qw(dirname);
use File::Path qw(mkpath);
use File::Spec::Functions qw(catdir catfile);
use HTML::Entities qw(decode_entities encode_entities);
use Image::Scale;
use JSON::XS;
use POSIX qw(ceil strftime);
use Time::Local qw(timelocal);
use URI::Escape qw(uri_escape_utf8);

use Slim::Networking::SimpleAsyncHTTP;
use Slim::Utils::Log;
use Slim::Utils::Prefs;
use Slim::Utils::Strings qw(string);
use Slim::Utils::Timers;

use constant KEEP     => 10;      # pictures kept in the history
use constant WEB_MAX  => 1600;    # longest edge of the browser version
use constant TRIES    => 8;       # attempts to find a random older picture
use constant UA       => 'Lyrion-ApodWallpaper/1.0';
use constant FIRST    => '2000-01-01';

# Screen size per device type (System:getMachine() on the device)
my %DEVICES = (
	fab4 => [480, 272],    # Squeezebox Touch
	baby => [320, 240],    # Squeezebox Radio
	jive => [240, 320],    # Squeezebox Controller
);

my %MODELS = (fab4 => 'Squeezebox Touch', baby => 'Squeezebox Radio');

my $log = Slim::Utils::Log->addLogCategory({
	category     => 'plugin.apodwallpaper',
	defaultLevel => 'INFO',
	description  => 'PLUGIN_APODWALLPAPER',
});

my $prefs = preferences('plugin.apodwallpaper');

$prefs->init({
	apiUrl          => 'https://api.nasa.gov/planetary/apod',
	apiKey          => 'DEMO_KEY',
	htmlFallback    => 1,
	llm             => 1,
	ollamaUrl       => 'http://localhost:11434',
	ollamaModel     => 'qwen2.5:7b',
	disabledPlayers => [],
	time1           => '06:15',
	time2           => '18:15',
	time3           => '',
	time4           => '',
	brightness      => 70,
	infoTime        => 20,
});

$prefs->setValidate({ validator => sub { $_[1] eq '' || $_[1] =~ /^([01]?\d|2[0-3]):[0-5]\d$/ } },
	qw(time1 time2 time3 time4));
$prefs->setValidate({ validator => 'intlimit', low => 30, high => 100 }, 'brightness');
$prefs->setValidate({ validator => 'intlimit', low => 3,  high => 120 }, 'infoTime');
$prefs->setChange(sub { schedule() }, qw(time1 time2 time3 time4));

my $json = JSON::XS->new->utf8->canonical;

my $busy;
my %status = (msg => '', time => 0);   # last fetch (for the settings page)
my @models;                            # known Ollama models
my $llmTest = '';                      # result of "Test connection"

sub getDisplayName { 'PLUGIN_APODWALLPAPER' }


sub initPlugin {
	my $class = shift;
	$class->SUPER::initPlugin(@_);

	mkpath(_dir()) unless -d _dir();

	if (main::WEBUI) {
		require Plugins::ApodWallpaper::Settings;
		Plugins::ApodWallpaper::Settings->new;
	}

	Slim::Web::Pages->addRawFunction(qr{^/apodwallpaper/}, \&_http);
	Slim::Web::Pages->addPageLinks('plugins', { PLUGIN_APODWALLPAPER => 'apodwallpaper/' });
	Slim::Control::Jive::registerExtensionProvider('apodwallpaper', \&_extensions);

	schedule();
	refreshModels();

	# no picture yet: fetch one soon
	Slim::Utils::Timers::setTimer(undef, time() + 20, sub { run() }) unless @{ _state() };
}


sub shutdownPlugin {
	Slim::Utils::Timers::killTimers(undef, \&_timerFired);
}


# --- Storage ------------------------------------------------------------------

sub _dir { catdir(preferences('server')->get('cachedir'), 'ApodWallpaper') }

sub _slurp {
	my $file = shift;
	open(my $fh, '<:raw', $file) or return;
	local $/;
	my $data = <$fh>;
	close $fh;
	return $data;
}

sub _write {
	my ($file, $data) = @_;
	my $tmp = "$file.tmp";
	open(my $fh, '>:raw', $tmp) or do { $log->error("Cannot write $tmp: $!"); return };
	print $fh $data;
	close $fh;
	rename $tmp, $file;
}

sub _state {
	my $data = _slurp(catfile(_dir(), 'state.json'));
	my $state = $data ? eval { $json->decode($data) } : undef;
	return ref $state eq 'ARRAY' ? $state : [];
}

sub _saveState { _write(catfile(_dir(), 'state.json'), $json->encode($_[0])) }

sub status   { \%status }
sub models   { \@models }
sub llmTest  { $llmTest }
sub current  { _state()->[0] }
sub devices  { \%MODELS }

sub _setStatus {
	my ($msg, $error) = @_;
	%status = (msg => $msg, error => $error ? 1 : 0, time => time());
	$error ? $log->warn($msg) : $log->info($msg);
}


# --- Schedule ----------------------------------------------------------------

sub nextRun {
	my $now = time();
	my $next;
	for my $t (grep { /^\d{1,2}:\d{2}$/ } map { $prefs->get("time$_") } 1..4) {
		my ($h, $m) = split /:/, $t;
		for my $day (0, 1) {
			my @lt = localtime($now + $day * 86400);
			my $ts = timelocal(0, $m, $h, $lt[3], $lt[4], $lt[5]);
			next if $ts <= $now;
			$next = $ts if !$next || $ts < $next;
			last;
		}
	}
	return $next;
}

sub schedule {
	Slim::Utils::Timers::killTimers(undef, \&_timerFired);
	my $next = nextRun() or return;
	main::INFOLOG && $log->is_info && $log->info('Next fetch: ' . localtime($next));
	Slim::Utils::Timers::setTimer(undef, $next, \&_timerFired);
}

sub _timerFired {
	run();
	schedule();
}


# --- Fetch -----------------------------------------------------------------------

# Fetches a new picture: today's, or - if already present or a video - a
# random older one.
sub run {
	my $cb = shift || sub {};
	return $cb->(0) if $busy;
	$busy = 1;
	_setStatus(string('PLUGIN_APODWALLPAPER_RUNNING'));

	my $state = _state();
	my %have  = map { $_->{date} => 1 } @$state;
	my $tries = 0;

	my $done = sub {
		$busy = 0;
		$cb->(@_);
	};

	my $try;
	$try = sub {
		my $date = shift;
		_apod($date, sub {
			my $entry = shift;
			if ($entry && !$have{ $entry->{date} }) {
				undef $try;
				return _process($entry, $state, $done);
			}
			if (++$tries > TRIES) {
				undef $try;
				_setStatus(string('PLUGIN_APODWALLPAPER_NOIMAGE'), 1);
				return $done->(0);
			}
			$try->(_randomDate(\%have));
		});
	};
	$try->(undef);
}

sub _randomDate {
	my $have = shift;
	my ($y, $m, $d) = split /-/, FIRST;
	my $first = timelocal(0, 0, 12, $d, $m - 1, $y);
	for (1..20) {
		my $date = strftime('%Y-%m-%d', localtime($first + int(rand(time() - $first))));
		return $date unless $have->{$date};
	}
	return strftime('%Y-%m-%d', localtime($first + int(rand(time() - $first))));
}

sub _get {
	my ($url, $ok, $err, $timeout) = @_;
	Slim::Networking::SimpleAsyncHTTP->new(
		sub { $ok->($_[0]->content) },
		sub { $err->($_[1]) },
		{ timeout => $timeout || 60 },
	)->get($url, 'User-Agent' => UA);
}

# APOD entry { date, title, explanation, url } or undef (e.g. a video)
sub _apod {
	my ($date, $cb) = @_;

	my $api = $prefs->get('apiUrl');
	return _apodHtml($date, $cb) unless $api;

	my $url = $api . ($api =~ /\?/ ? '&' : '?') . 'api_key=' . uri_escape_utf8($prefs->get('apiKey') || 'DEMO_KEY');
	$url .= "&date=$date" if $date;

	_get($url, sub {
		my $d = eval { $json->decode(shift) };
		if (ref $d eq 'HASH' && $d->{date}) {
			return $cb->(undef) unless ($d->{media_type} || '') eq 'image' && $d->{url};
			return $cb->({
				date        => $d->{date},
				title       => $d->{title} // '',
				explanation => $d->{explanation} // '',
				url         => $d->{url},
			});
		}
		$log->warn('APOD API: unexpected response, using website');
		_apodHtml($date, $cb);
	}, sub {
		$log->warn("APOD API: $_[0], using website");
		_apodHtml($date, $cb);
	});
}

my %MONTHS = (january => 1, february => 2, march => 3, april => 4, may => 5, june => 6, july => 7,
	august => 8, september => 9, october => 10, november => 11, december => 12);

# Fallback via the website. APOD now lives on science.nasa.gov;
# apod.nasa.gov/apod/apYYMMDD.html redirects to the respective article.
sub _apodHtml {
	my ($date, $cb) = @_;
	return $cb->(undef) unless $prefs->get('htmlFallback');

	my $fail = sub { $log->warn("APOD website: $_[0]"); $cb->(undef) };

	if (!$date) {
		# index page: find the newest article 'apod-YYYY-month-D-...'
		return _get('https://science.nasa.gov/apod/', sub {
			my $html = decode('UTF-8', shift);
			my ($best, $bestUrl);
			while ($html =~ m{(https://science\.nasa\.gov/image-article/apod-(\d{4})-([a-z]+)-(\d{1,2})-[^"']+)}g) {
				my ($u, $y, $mon, $d) = ($1, $2, $MONTHS{$3}, $4);
				next unless $mon;
				my $iso = sprintf('%04d-%02d-%02d', $y, $mon, $d);
				($best, $bestUrl) = ($iso, $u) if !$best || $iso gt $best;
			}
			return $cb->(undef) unless $best;
			_apodArticle($bestUrl, $best, $cb, $fail);
		}, $fail);
	}

	my ($y, $m, $d) = split /-/, $date;
	_apodArticle(sprintf('https://apod.nasa.gov/apod/ap%02d%02d%02d.html', $y % 100, $m, $d), $date, $cb, $fail);
}

sub _apodArticle {
	my ($url, $date, $cb, $fail) = @_;
	_get($url, sub {
		my $html = decode('UTF-8', shift);
		my ($img) = $html =~ /<meta property="og:image" content="([^"]+)"/;
		# skip videos and pages without an APOD picture
		return $cb->(undef) unless $img && $img =~ m{/apod/};
		my ($title) = $html =~ /<meta property="og:title" content="(?:APOD: [^-]*- )?(.*?)(?: - NASA Science)?"/;
		my $expl = '';
		while ($html =~ m{<p[^>]*>(.*?)</p>}gs) {
			my $t = _text($1);
			if ($t =~ s/^Explanation:\s*//) {
				$expl = $t;
				last;
			}
		}
		$cb->({
			date        => $date,
			title       => decode_entities($title // ''),
			explanation => $expl,
			url         => decode_entities($img),
		});
	}, $fail);
}

sub _text {
	my $t = shift;
	$t =~ s/<[^>]+>//g;
	$t = decode_entities($t);
	$t =~ s/\s+/ /g;
	$t =~ s/^\s+|\s+$//g;
	return $t;
}


# --- Caption -----------------------------------------------------------------

# Translate the title into German with a local Ollama model; without it the
# English title is used.
sub translate {
	my ($title, $cb) = @_;
	$title =~ s/^\s+|\s+$//g;
	return $cb->($title) unless $prefs->get('llm') && $prefs->get('ollamaUrl') && $title ne '';

	my $prompt = join('',
		"Du übersetzt Titel von Astronomie-Fotos ins Deutsche. Regeln: genau übersetzen, ",
		"nichts hinzufügen, keine Klammern, keine Erklärungen, korrekte Umlaute (ä, ö, ü, ß). ",
		"Eigennamen und Katalognamen (NGC 6744, M31, BepiColombo) bleiben unverändert. ",
		"Sternbilder deutsch benennen (Cygnus = Schwan, Virgo = Jungfrau).\n\n",
		"Beispiele:\n",
		"The Milky Way over Monument Valley -> Die Milchstraße über dem Monument Valley\n",
		"Comet NEOWISE at Sunset -> Komet NEOWISE bei Sonnenuntergang\n",
		"Galaxies in Virgo -> Galaxien in der Jungfrau\n",
		"Northern Lights over Iceland -> Nördliche Polarlichter über Island\n\n",
		"Titel: $title\n\n",
		'Antworte nur mit JSON: {"caption": "<deutscher Titel>"}',
	);
	my $body = $json->encode({
		model   => $prefs->get('ollamaModel'),
		stream  => JSON::XS::false,
		format  => 'json',
		options => { temperature => 0 },
		prompt  => $prompt,
	});

	(my $url = $prefs->get('ollamaUrl')) =~ s{/+$}{};
	Slim::Networking::SimpleAsyncHTTP->new(
		sub {
			my $cap = eval {
				my $outer = $json->decode($_[0]->content);
				JSON::XS->new->decode($outer->{response})->{caption};
			} // '';
			$cap =~ s/^(Titel|Title)\s*:\s*//;
			$cap =~ s/\s*\([^)]*\)//g;
			$cap =~ s/^[\s"]+|[\s"]+$//g;
			if (length($cap) >= 3 && length($cap) <= 120) {
				return $cb->($cap);
			}
			$log->warn("Unusable Ollama response: '$cap'");
			$cb->($title);
		},
		sub {
			$log->warn("Ollama error: $_[1]");
			$cb->($title, $_[1]);
		},
		{ timeout => 300 },
	)->post("$url/api/generate", 'Content-Type' => 'application/json', $body);
}

sub testLlm {
	$llmTest = string('PLUGIN_APODWALLPAPER_TEST_RUNNING');
	my $title = 'The Milky Way over the Alps';
	translate($title, sub {
		my ($cap, $err) = @_;
		$llmTest = $err ? string('PLUGIN_APODWALLPAPER_TEST_ERROR') . " $err"
		         : !$prefs->get('llm') ? string('PLUGIN_APODWALLPAPER_TEST_OFF')
		         : "$title → $cap";
	});
}

sub refreshModels {
	(my $url = $prefs->get('ollamaUrl') || '') =~ s{/+$}{};
	return unless $url;
	_get("$url/api/tags", sub {
		my $d = eval { $json->decode(shift) };
		@models = sort map { $_->{name} } @{ ref $d eq 'HASH' && $d->{models} || [] };
	}, sub { @models = () }, 10);
}


# --- Images -----------------------------------------------------------------------

sub _process {
	my ($entry, $state, $cb) = @_;

	main::INFOLOG && $log->info("Loading $entry->{date} '$entry->{title}' from $entry->{url}");

	translate($entry->{title}, sub {
		$entry->{caption} = shift;

		_get($entry->{url}, sub {
			my $data = shift;
			my $ok = eval { _images($entry->{date}, \$data); 1 };
			if (!$ok) {
				_setStatus(string('PLUGIN_APODWALLPAPER_IMAGE_ERROR') . " $@", 1);
				return $cb->(0);
			}

			$entry->{page} = _pageUrl($entry->{date});
			my @new = ($entry, grep { $_->{date} ne $entry->{date} } @$state);
			for my $old (splice(@new, KEEP)) {
				unlink glob(catfile(_dir(), "$old->{date}*.jpg"));
			}
			_saveState(\@new);
			_setStatus("$entry->{date}: $entry->{caption}");
			$cb->(1);
		}, sub {
			_setStatus(string('PLUGIN_APODWALLPAPER_IMAGE_ERROR') . " $_[0]", 1);
			$cb->(0);
		}, 120);
	});
}

# Browser version plus, per device type, a picture that covers the whole
# screen (the applet does the cropping and dimming).
sub _images {
	my ($date, $dataref) = @_;

	my $im = Image::Scale->new($dataref) or die "unknown image format\n";
	my ($w, $h) = ($im->width, $im->height);
	die "empty image\n" unless $w && $h;

	my $s = WEB_MAX / ($w > $h ? $w : $h);
	$s = 1 if $s > 1;
	$im->resize({ width => int($w * $s + 0.5), height => int($h * $s + 0.5) });
	$im->save_jpeg(catfile(_dir(), "$date.jpg"), 88);

	for my $machine (sort keys %DEVICES) {
		my ($tw, $th) = @{ $DEVICES{$machine} };
		my $f = $tw / $w > $th / $h ? $tw / $w : $th / $h;
		my $img = Image::Scale->new($dataref);
		$img->resize({ width => ceil($w * $f), height => ceil($h * $f) });
		$img->save_jpeg(catfile(_dir(), "$date-$machine.jpg"), 90);
	}
}

sub _pageUrl {
	my ($y, $m, $d) = split /-/, shift;
	return sprintf('https://apod.nasa.gov/apod/ap%02d%02d%02d.html', $y % 100, $m, $d);
}


# --- HTTP: /apodwallpaper/... -------------------------------------------------------

sub _http {
	my ($httpClient, $response) = @_;

	my $uri  = $response->request->uri;
	my %q    = $uri->query_form;
	(my $path = $uri->path) =~ s{^/apodwallpaper/?}{};

	if ($path eq '' || $path eq 'index.html') {
		return _send($httpClient, $response, 200, 'text/html; charset=utf-8', Encode::encode('UTF-8', _page()));
	}
	if ($path eq 'info.txt') {
		return _send($httpClient, $response, 200, 'text/plain; charset=utf-8', _info($q{mac}, $q{machine}));
	}
	if ($path eq 'ApodWallpaper.zip') {
		my $zip = _slurp(_appletZip());
		return _send($httpClient, $response, 200, 'application/zip', $zip) if defined $zip;
	}
	if ($path =~ /^(\d{4}-\d\d-\d\d(?:-(?:fab4|baby|jive))?)\.jpg$/) {
		my $data = _slurp(catfile(_dir(), "$1.jpg"));
		return _send($httpClient, $response, 200, 'image/jpeg', $data) if defined $data;
	}
	_send($httpClient, $response, 404, 'text/plain', "not found\n");
}

sub _send {
	my ($httpClient, $response, $code, $type, $body) = @_;
	$response->code($code);
	$response->content_type($type);
	$response->content_length(length $body);
	$response->header('Cache-Control' => 'no-cache');
	$response->header('Connection' => 'close');
	Slim::Web::HTTP::addHTTPResponse($httpClient, $response, \$body);
}

sub isEnabled {
	my $mac = lc(shift // '');
	return !grep { lc($_) eq $mac } @{ $prefs->get('disabledPlayers') || [] };
}

# For the applet: simple key=value lines (UTF-8)
sub _info {
	my ($mac, $machine) = @_;
	my %info = (
		enabled    => isEnabled($mac) ? 1 : 0,
		brightness => $prefs->get('brightness'),
		infoTime   => $prefs->get('infoTime'),
	);
	if (my $cur = current()) {
		$info{date}    = $cur->{date};
		$info{caption} = $cur->{caption} || $cur->{title};
		$info{image}   = "/apodwallpaper/$cur->{date}-$machine.jpg" if $machine && $DEVICES{$machine};
	}
	my $txt = join('', map { my $v = $info{$_}; $v =~ s/[\r\n]+/ /g; "$_=$v\n" } sort keys %info);
	return Encode::encode('UTF-8', $txt);
}


# --- Applet for the devices (Applet Installer) ---------------------------------------

sub _appletZip { catfile(dirname(__FILE__), 'applet', 'ApodWallpaper.zip') }

sub _appletVersion {
	my $v = _slurp(catfile(dirname(__FILE__), 'applet', 'version.txt')) // '';
	$v =~ s/\s+//g;
	return $v;
}

sub _extensions {
	my $args = shift;
	my @res;
	if ($args->{type} eq 'applet' && (!$args->{target} || $DEVICES{ $args->{target} })) {
		my $zip = _slurp(_appletZip());
		if (defined $zip) {
			push @res, {
				name    => 'ApodWallpaper',
				version => _appletVersion(),
				title   => string('PLUGIN_APODWALLPAPER'),
				desc    => string('PLUGIN_APODWALLPAPER_APPLET_DESC'),
				creator => 'ApodWallpaper',
				relurl  => '/apodwallpaper/ApodWallpaper.zip',
				url     => Slim::Utils::Network::serverURL() . '/apodwallpaper/ApodWallpaper.zip',
				sha     => sha1_hex($zip),
			};
		}
	}
	$args->{cb}->(@{ $args->{pt} }, \@res);
}


# --- Overview page ---------------------------------------------------------------------

sub _de { shift }   # ISO date, language neutral

sub _page {
	my $state = _state();
	my $e = sub { encode_entities(shift // '', '<>&"') };
	my $next = nextRun();

	my $body;
	if (my $cur = $state->[0]) {
		my $history = join("\n", map {
			sprintf('<a class="item" href="%s" title="%s"><img src="%s.jpg" loading="lazy" alt=""><span>%s<small>%s</small></span></a>',
				$e->($_->{page} || _pageUrl($_->{date})), $e->($_->{title}), $e->($_->{date}),
				$e->($_->{caption} || $_->{title}), _de($_->{date}))
		} @$state[1 .. $#$state]);

		$body = sprintf(<<'HTML',
<p class="sub">%s &middot; NASA Astronomy Picture of the Day, %s</p>
<h1>%s</h1>
<p class="sub">%s &middot; <a href="%s">NASA</a></p>
<a href="%s.jpg"><img class="hero" src="%s.jpg" alt="%s"></a>
<p class="expl">%s</p>
<h2>%s</h2>
<div class="grid">
%s
</div>
HTML
			$e->(string('PLUGIN_APODWALLPAPER_CURRENT')), _de($cur->{date}),
			$e->($cur->{caption} || $cur->{title}),
			$e->($cur->{title}), $e->($cur->{page} || _pageUrl($cur->{date})),
			$e->($cur->{date}), $e->($cur->{date}), $e->($cur->{title}),
			$e->($cur->{explanation}),
			$e->(string('PLUGIN_APODWALLPAPER_HISTORY')), $history);
	}
	else {
		$body = '<h1>' . $e->(string('PLUGIN_APODWALLPAPER_NONE')) . '</h1>';
	}

	my $footer = $e->(string('PLUGIN_APODWALLPAPER_NEXT')) . ' '
		. ($next ? strftime('%Y-%m-%d %H:%M', localtime($next)) : '-')
		. ' &middot; <a href="/plugins/ApodWallpaper/settings/basic.html">'
		. $e->(string('SETTINGS')) . '</a>';

	return sprintf(<<'HTML', $e->(string('PLUGIN_APODWALLPAPER')), $body, $footer);
<!DOCTYPE html>
<html><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>%s</title>
<style>
body{margin:0;background:#0d0f14;color:#e6e6e6;font:16px/1.5 system-ui,sans-serif}
main{max-width:1100px;margin:0 auto;padding:24px}
h1{font-size:1.7em;margin:.2em 0 0}
.sub{color:#9aa3b2;margin:0 0 16px}
.hero{display:block;width:100%%;border-radius:8px;background:#000}
.expl{color:#c3c9d4;max-width:80ch}
h2{font-size:1.15em;margin:32px 0 12px;color:#9aa3b2;font-weight:600}
.grid{display:grid;grid-template-columns:repeat(auto-fill,minmax(200px,1fr));gap:16px}
.item{color:inherit;text-decoration:none;background:#171a22;border-radius:8px;overflow:hidden}
.item img{width:100%%;aspect-ratio:16/10;object-fit:cover;display:block}
.item span{display:block;padding:8px 10px;font-size:.92em}
small{display:block;color:#9aa3b2}
a{color:#8ab4f8} footer{color:#6b7280;font-size:.85em;margin-top:32px}
</style></head><body><main>
%s
<footer>%s</footer>
</main></body></html>
HTML
}

1;
