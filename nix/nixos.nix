# SPDX-License-Identifier: AGPL-3.0-only
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.spotrak;
  inherit (lib) mkDefault mkIf optionals;
  webDeno = "${pkgs.deno}/bin/deno run -A --cached-only web/server.ts";

  authority =
    port:
    "${if lib.hasInfix ":" cfg.address then "[${cfg.address}]" else cfg.address}:${toString port}";
in
{
  imports = [ ./options.nix ];

  config = mkIf cfg.enable {
    users.users.${cfg.user} = {
      isSystemUser = true;
      group = cfg.group;
      home = cfg.stateDir;
    };
    users.groups.${cfg.group} = { };

    systemd.tmpfiles.rules = [
      "d ${cfg.stateDir} 0750 ${cfg.user} ${cfg.group} -"
      "d ${cfg.stateDir}/imports 0750 ${cfg.user} ${cfg.group} -"
      "d /var/lib/spotrak-web 0750 ${cfg.user} ${cfg.group} -"
    ];

    services.postgresql = mkIf cfg.database.createLocally {
      enable = true;
      ensureDatabases = [ "spotrak" ];
      ensureUsers = [
        {
          name = cfg.user;
          ensureDBOwnership = true;
          ensureClauses.login = true;
        }
      ];
    };

    services.nginx = mkIf cfg.nginx.enable {
      enable = true;
      virtualHosts.${cfg.nginx.hostName} = {
        forceSSL = mkDefault true;
        enableACME = mkDefault true;
        locations = {
          "/api/" = {
            proxyPass = "http://${authority cfg.backendPort}";
            recommendedProxySettings = true;
          };

          "/" = {
            root = "${cfg.webPackage}/web/dist/client";
            tryFiles = "$uri @ssr";
          };

          "@ssr" = {
            proxyPass = "http://${authority cfg.webPort}";
            proxyWebsockets = true;
            recommendedProxySettings = true;
          };
        };
      };
    };

    systemd.services.spotrak = {
      description = "spotrak backend (axum + postgres)";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [
        "network-online.target"
      ]
      ++ optionals cfg.database.createLocally [ "postgresql.service" ];
      requires = optionals cfg.database.createLocally [ "postgresql.service" ];

      environment = {
        DATABASE_URL = cfg.database.url;
        API_ENDPOINT = cfg.apiEndpoint;
        CLIENT_ENDPOINT = cfg.clientEndpoint;
        CORS = cfg.cors;
        SPOTIFY_PUBLIC = cfg.spotifyPublic;
        HOST = cfg.address;
        PORT = toString cfg.backendPort;
        IMPORT_DIR = "${cfg.stateDir}/imports";
      }
      // cfg.settings;

      serviceConfig = {
        User = cfg.user;
        Group = cfg.group;
        EnvironmentFile = cfg.environmentFile;
        WorkingDirectory = cfg.stateDir;
        ExecStart = "${lib.getExe cfg.package} serve";
        Restart = "on-failure";
        RestartSec = 5;
      };
    };

    systemd.services.spotrak-web = {
      description = "spotrak web frontend (astro SSR on deno)";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      after = [
        "network-online.target"
        "spotrak.service"
      ];

      environment = {
        HOST = cfg.address;
        PORT = toString cfg.webPort;
        SERVER_API_ENDPOINT = "http://${authority cfg.backendPort}";
        HOME = "/var/lib/spotrak-web";
        DENO_DIR = "/var/lib/spotrak-web/deno";
        DENO_NO_UPDATE_CHECK = "1";
      };

      serviceConfig = {
        User = cfg.user;
        Group = cfg.group;
        WorkingDirectory = cfg.webPackage;
        ExecStart = webDeno;
        Restart = "on-failure";
        RestartSec = 5;
      };
    };
  };
}
