{ config, lib, pkgs, ... }:
with lib;
let
  cfg = config.rockcfg.virtualSurround;

  hrtf = "${pkgs.libmysofa}/share/libmysofa/MIT_KEMAR_normal_pinna.sofa";

  # Degrees counter-clockwise from straight ahead (ITU 7.1 layout).
  speakers = {
    FL = 30.0;
    FR = 330.0;
    FC = 0.0;
    SL = 90.0;
    SR = 270.0;
    RL = 150.0;
    RR = 210.0;
  };
  names = attrNames speakers;
  inputNumber = name: toString (1 + lists.findFirstIndex (n: n == name) null names);

  # KEMAR was measured in free field: played raw over headphones, 45 Hz sits
  # ~38 dB below 2-3 kHz (small speaker plus ear-canal resonance). These filters
  # flatten the average of the seven positions to about +-2 dB, 40 Hz-12 kHz.
  # Same EQ on both ears, so the level/time differences that carry direction stay.
  compensation = [
    { type = "bq_lowshelf"; freq = 67.0; q = 1.0; gain = 16.8; }
    { type = "bq_lowshelf"; freq = 67.0; q = 1.0; gain = 10.3; }
    { type = "bq_peaking"; freq = 103.3; q = 0.74; gain = 5.9; }
    { type = "bq_peaking"; freq = 324.0; q = 0.31; gain = 8.3; }
    { type = "bq_peaking"; freq = 2228.0; q = 2.0; gain = -14.1; }
    { type = "bq_peaking"; freq = 3324.0; q = 2.25; gain = -4.9; }
  ];

  # mix (seven HRTF outputs) -> eq -> out (adds LFE), one chain per ear
  earNodes = ear: [
    { type = "builtin"; label = "mixer"; name = "mix${ear}"; }
    {
      type = "builtin";
      label = "param_eq";
      name = "eq${ear}";
      config.filters = compensation;
    }
    {
      type = "builtin";
      label = "mixer";
      name = "out${ear}";
      control = { "Gain 1" = cfg.gain; "Gain 2" = cfg.gain; };
    }
  ];
  earLinks = ear:
    map (n: { output = "${n}:Out ${ear}"; input = "mix${ear}:In ${inputNumber n}"; }) names
    ++ [
      { output = "mix${ear}:Out"; input = "eq${ear}:In 1"; }
      { output = "eq${ear}:Out 1"; input = "out${ear}:In 1"; }
      { output = "LFE:Out"; input = "out${ear}:In 2"; }
    ];

  # Runs as its own PipeWire client so the sink can come and go with the headset.
  conf = (pkgs.formats.json { }).generate "virtual-surround.conf" {
    "context.spa-libs" = {
      "audio.convert.*" = "audioconvert/libspa-audioconvert";
      "support.*" = "support/libspa-support";
    };
    "context.modules" = [
      { name = "libpipewire-module-rt"; flags = [ "ifexists" "nofail" ]; }
      { name = "libpipewire-module-protocol-native"; }
      { name = "libpipewire-module-client-node"; }
      { name = "libpipewire-module-adapter"; }
      {
        name = "libpipewire-module-filter-chain";
        args = {
          "node.description" = "Virtual Surround 7.1";
          "media.name" = "Virtual Surround 7.1";
          "filter.graph" = {
            nodes =
              mapAttrsToList (name: azimuth: {
                type = "sofa";
                label = "spatializer";
                inherit name;
                config.filename = hrtf;
                control = {
                  Azimuth = azimuth;
                  Elevation = 0.0;
                  Radius = 1.4;
                };
              }) speakers
              ++ [
                # Bass carries no direction, so LFE goes to both ears as is.
                { type = "builtin"; label = "copy"; name = "LFE"; }
              ]
              ++ earNodes "L"
              ++ earNodes "R";
            links = earLinks "L" ++ earLinks "R";
            inputs = map (n: "${n}:In") [ "FL" "FR" "FC" "LFE" "RL" "RR" "SL" "SR" ];
            outputs = [ "outL:Out" "outR:Out" ];
          };
          "capture.props" = {
            "node.name" = "effect_input.virtual_surround";
            "media.class" = "Audio/Sink";
            "audio.channels" = 8;
            "audio.position" = [ "FL" "FR" "FC" "LFE" "RL" "RR" "SL" "SR" ];
          };
          "playback.props" = {
            "node.name" = "effect_output.virtual_surround";
            "node.passive" = true;
            "audio.channels" = 2;
            "audio.position" = [ "FL" "FR" ];
            "target.object" = cfg.target;
            # Wait silently for the headset instead of playing on the speakers.
            "node.dont-fallback" = true;
            "node.linger" = true;
          };
        };
      }
    ];
  };

  device = "dev-surround_headset.device";
in
{
  options.rockcfg.virtualSurround = {
    enable = mkEnableOption "a virtual 7.1 sink rendered to stereo headphones with an HRTF";
    target = mkOption {
      type = types.str;
      description = "node.name of the stereo headphone sink to render to.";
    };
    usb = {
      vendor = mkOption {
        type = types.str;
        description = "USB vendor ID of the headset; the sink exists only while it is plugged in.";
      };
      product = mkOption {
        type = types.str;
        description = "USB product ID of the headset.";
      };
    };
    gain = mkOption {
      type = types.float;
      default = 0.4;
      description = "Output gain; headroom for summing eight channels into two.";
    };
  };

  # A separate sink, not a smart filter: pick it for 5.1/7.1 games and films,
  # and the headset's own sink for stereo or for games with built-in HRTF.
  config = mkIf cfg.enable {
    services.udev.extraRules = ''
      SUBSYSTEM=="sound", KERNEL=="controlC*", ATTRS{idVendor}=="${cfg.usb.vendor}", ATTRS{idProduct}=="${cfg.usb.product}", TAG+="systemd", ENV{SYSTEMD_ALIAS}+="/dev/surround_headset", ENV{SYSTEMD_USER_WANTS}+="virtual-surround.service"
    '';

    systemd.user.services.virtual-surround = {
      description = "Virtual 7.1 surround sink";
      # udev starts it on plug-in; this covers login and PipeWire restarts.
      wantedBy = [ "pipewire.service" ];
      bindsTo = [ "pipewire.service" device ];
      after = [ "pipewire.service" "wireplumber.service" device ];
      serviceConfig = {
        ExecStart = "${config.services.pipewire.package}/bin/pipewire -c ${conf}";
        Restart = "on-failure";
        Slice = "session.slice";
      };
    };
  };
}
