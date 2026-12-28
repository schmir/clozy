The example examples/wifi-qr.clj makes an SVG or PDF of a QR code for a WLAN login.

  $ . "$TESTDIR/../setup.sh"
  $ EX="$TESTDIR/../../examples"

The help text shows the options and an example of the config file.

  $ clozy run $EX/wifi-qr.clj --help
  usage: wifi-qr.clj [options]
  
    -c, --config <file>  EDN file with the login. (required)
    -o, --out <file>     Write the SVG here, or a PDF for a name that ends in .pdf
                         (default: SVG on standard output).
    -h, --help           Show this help.
  
  The config file is EDN. :auth is :wpa (default), :wep or :nopass.
  :password is not needed for :nopass. :hidden is optional. Example:
  
    {:ssid "Example Net"
     :password "correct horse battery"
     :auth :wpa
     :hidden false}

The SVG goes to standard output. The checksum guards the QR modules. The
SVG for this login decodes to WIFI:T:WPA;S:Example Net;P:correct horse
battery;;. Change the checksum only after a decoder reads the new image.

  $ clozy run $EX/wifi-qr.clj -c $EX/wifi.edn > out.svg
  $ head -c 59 out.svg; echo
  <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 41 49"
  $ sed -n 2p out.svg
  <title>Wi-Fi Example Net</title>
  $ cksum < out.svg
  1856157860 4637

With -o, the SVG goes to a file.

  $ clozy run $EX/wifi-qr.clj -c $EX/wifi.edn -o file.svg
  wrote file.svg
  $ cmp out.svg file.svg

A name that ends in .pdf makes rsvg-convert run. It gets the SVG on its input.

  $ mkdir bin
  $ cat > bin/rsvg-convert <<'EOS'
  > #!/bin/sh
  > echo "rsvg-convert $*" > args
  > for last; do :; done
  > cat > "$last"
  > EOS
  $ chmod +x bin/rsvg-convert
  $ PATH="$PWD/bin:$PATH" clozy run $EX/wifi-qr.clj -c $EX/wifi.edn -o file.PDF
  wrote file.PDF
  $ cat args
  rsvg-convert -f pdf -o file.PDF
  $ cmp out.svg file.PDF

A program that fails, or is missing, is an error.

  $ printf '#!/bin/sh\necho boom >&2\nexit 3\n' > bin/rsvg-convert
  $ PATH="$PWD/bin:$PATH" clozy run $EX/wifi-qr.clj -c $EX/wifi.edn -o x.pdf
  rsvg-convert failed: boom
  [1]
  $ rm bin/rsvg-convert
  $ PATH="$(dirname "$CLOZY")" clozy run $EX/wifi-qr.clj -c $EX/wifi.edn -o x.pdf
  rsvg-convert failed: rsvg-convert is not installed
  [1]

An open network with a non-ASCII name, and a name that needs escapes.

  $ echo '{:ssid "Café €😀" :auth :nopass}' > open.edn
  $ clozy run $EX/wifi-qr.clj -c open.edn | sed -n 2p
  <title>Wi-Fi Café €😀</title>
  $ echo '{:ssid "a<b&c" :password "x;y"}' > esc.edn
  $ clozy run $EX/wifi-qr.clj -c esc.edn | sed -n 2p
  <title>Wi-Fi a&lt;b&amp;c</title>

Wrong options print a message and exit with 2.

  $ clozy run $EX/wifi-qr.clj
  Required option: --config
  [2]
  $ clozy run $EX/wifi-qr.clj -x
  Unknown option: -x
  [2]
