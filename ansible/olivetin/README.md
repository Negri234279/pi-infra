# Panel de Ansible (OliveTin)

**https://ansible.negri.es** — solo LAN/VPN, con login. Un botón por playbook, con sus tags y
flags en desplegables. Cada ejecución muestra primero el comando equivalente, para poder repetirlo
en la terminal.

| Fichero | Para qué |
|---|---|
| `config.yaml` | Botones, tags y opciones. Es lo que se edita al añadir un playbook o un tag |
| `play.sh` | Valida lo elegido en el formulario y llama a `../run.sh` |
| `sync-config.sh` | Publica `config.yaml` en `/var/lib/olivetin` (lo usan el deploy y el servicio) |
| `set-password.sh` | Crea o cambia la contraseña (`olivetin.env`, fuera de git) |

Corre nativo en el rpi5 (systemd, unidad `OliveTin`) con el usuario dueño del clon, así que usa su
Ansible, sus claves SSH y `run.sh`: las ejecuciones siguen saliendo en Grafana.

## Puesta en marcha (una vez, en el rpi5)

```bash
sudo apt install -y argon2
cd ~/pi-infra/ansible
./olivetin/set-password.sh                 # usuario: negri
./run.sh playbooks/bootstrap-hub.yml       # añade -K si sudo te pide contraseña
curl http://192.168.1.7:1337/readyz        # OK
```

El dominio lo crea proxy-control a partir de `apps/proxy-control/domains.d/hub.yaml`
(necesita `FILE_DOMAINS_ENABLED=true`, como los demás ficheros de esa carpeta).

> ⚠️ El sync de proxy-control sobrescribe `domains.d/` con la carpeta de SU repo y borra lo que no
> esté allí (pasó con `nas.yaml` y `network.yaml` en #44). Copia `hub.yaml` también a ese repo.

`bootstrap-hub.yml` se lanza siempre desde la terminal: reinicia el panel y cortaría su propia
ejecución. Por eso no tiene botón ni está en `site.yml`.

## Día a día

- **Cambiar botones:** edita `config.yaml` y haz push; el deploy lo aplica en caliente.
- **Cambiar la contraseña:** `./olivetin/set-password.sh && sudo systemctl restart OliveTin`.
  Las sesiones ya abiertas siguen valiendo; para cerrarlas todas, borra antes
  `/var/lib/olivetin/sessions.yaml`.
- **Actualizar OliveTin:** sube versión y checksum en `roles/olivetin/defaults/main.yml` y repite
  `bootstrap-hub.yml`.
- **Logs del panel:** `journalctl -u OliveTin`.

Los playbooks corren de uno en uno; el resto espera en cola. Un `deploy.sh` que aplique cambios del
NAS no pasa por esa cola.

## Referencia de flags

`./run.sh <playbook> [flags]`, desde `~/pi-infra/ansible`. ✔ = disponible en el panel.

| Flag | Qué hace | Panel |
|---|---|---|
| `--tags a,b` | Solo las tareas con esos tags. Los roles opt-in (`never`) solo corren así | ✔ |
| `--skip-tags a,b` | Todo menos esos tags | |
| `--list-tasks` | Lista lo que correría, sin conectarse a nada | ✔ |
| `--list-tags`, `--list-hosts` | Tags que admite el playbook / hosts a los que afecta | ✔ |
| `--syntax-check` | Valida la sintaxis | ✔ |
| `--check` | Simula. Se salta los `command`, así que los roles que leen su salida (NAS, VM dev) fallan | ✔ solo Proxmox |
| `--diff` | Muestra qué cambia en cada fichero | ✔ |
| `-v` … `-vvvv` | Más detalle | ✔ |
| `-e var=valor` | Sobrescribe una variable (tabla siguiente) | ✔ |
| `--limit host` | Solo ese host o grupo. Útil con `site.yml` | |
| `--start-at-task "nombre"` | Reanuda desde una tarea | |
| `--step` | Pregunta antes de cada tarea (interactivo) | |
| `-K` | Pide la contraseña de sudo (interactivo) | |

| Variable (`-e …=true`) | Playbook | Efecto |
|---|---|---|
| `truenas_compose_pull` | bootstrap-truenas, tag `docker` | Descarga imágenes nuevas de monitorización |
| `truenas_media_pull` | bootstrap-truenas, tag `media` | Descarga imágenes nuevas del stack multimedia |
| `truenas_nextcloud_pull` | bootstrap-truenas, tag `nextcloud` | Descarga imágenes nuevas de Nextcloud |
| `dev_vm_recreate` | provision-dev-vm | **Destruye** la VM dev y la vuelve a clonar |
| `dev_vm_rebuild_template` | provision-dev-vm, tag `template` | Destruye y reconstruye la plantilla |

Los tags de cada playbook están descritos en `config.yaml` y en los propios formularios.
