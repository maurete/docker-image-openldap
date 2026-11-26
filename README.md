# OpenLDAP Docker

Imagen Docker de un servidor OpenLDAP standalone: un solo dominio, sin
replicación. En el primer arranque configura el dominio, el usuario
administrador y los schemas indicados por variables de entorno; en
arranques siguientes detecta lo que ya existe y sólo aplica lo que falta.

## Uso rápido

```
docker run -d --name ldap \
  -e LDAP_DOMAIN=example.org \
  -e LDAP_ADMIN_PASSWORD=changeme \
  -e LDAP_CONFIG_PASSWORD=changeme \
  -p 389:389 \
  -v ldap_schema:/etc/ldap/schema \
  -v ldap_config:/etc/ldap/slapd.d \
  -v ldap_data:/var/lib/ldap \
  -v ldap_backups:/var/backups/ldap \
  eumau/openldap
```

`LDAP_DOMAIN` y `LDAP_ADMIN_PASSWORD` son obligatorias: el container aborta
el arranque si falta alguna de las dos.

## Variables de entorno

### Generales

* `LDAP_ADMIN_CN` (`admin`): cn del administrador del dominio. DN final:
  `cn=<LDAP_ADMIN_CN>,<LDAP_DOMAIN_DN>`.
* `LDAP_ADMIN_PASSWORD`: clave del administrador del dominio.
  **Obligatoria, sin valor por defecto.**
* `LDAP_CONFIG_PASSWORD` (= `LDAP_ADMIN_PASSWORD` por defecto): clave de
  `cn=admin,cn=config`. Se puede setear distinta a la del administrador
  del dominio.
* `LDAP_DOMAIN`: nombre del dominio (`example.org`). **Obligatoria.**
* `LDAP_DOMAIN_DN` (se calcula de `LDAP_DOMAIN`, ej. `dc=example,dc=org`):
  sólo hace falta setearla si el DN no es la conversión directa del
  nombre de dominio.
* `LDAP_SCHEMAS` (`core cosine inetorgperson misc nis`): schemas a
  cargar, separados por espacio. `core`, `cosine`, `nis` e
  `inetorgperson` vienen embebidos en `slapd`; también están disponibles
  `collective`, `corba`, `duaconf`, `dyngroup`, `java`, `misc`,
  `openldap`, `pmi` y `ppolicy`.
* `LDAP_MEMBEROF` (`true`): habilita el módulo y overlay `memberof`.

### Base de datos del dominio

* `LDAP_DOMAIN_ACCESS`: reglas `olcAccess`, una por línea (separadas por
  `\n`). Valor por defecto:
  ```
  {0}to attrs=userPassword by self write by anonymous auth by * none
  {1}to attrs=shadowLastChange by self write by * read
  {2}to * by * read
  ```
* `LDAP_DOMAIN_INDEX`: reglas `olcDbIndex`, una por línea. Valor por
  defecto:
  ```
  cn,uid eq
  member,memberUid eq
  objectClass eq
  uidNumber,gidNumber eq
  ```
* `LDAP_DOMAIN_LIMITS` (vacío): reglas `olcLimits`, una por línea.
* `LDAP_DOMAIN_OUS` (`People Alias Group`): unidades organizativas a
  crear bajo el dominio, separadas por espacio.

## Qué hace al arrancar

1. Si `/etc/ldap/schema`, `/etc/ldap/slapd.d` o `/var/lib/ldap` están
   vacíos (volúmenes nuevos), los siembra con los defaults de la imagen.
2. Levanta una instancia transitoria de `slapd` escuchando sólo en
   `ldapi:///` (socket unix, no expuesto en la red) para hacer la
   configuración inicial.
3. Setea la clave de `cn=admin,cn=config`, carga los schemas que falten,
   habilita `memberof` si corresponde, crea la base de datos del dominio
   (si no existe) y las entradas del DIT: el dominio, el usuario
   administrador y las OUs.
4. Mata la instancia transitoria y espera a que termine de salir.
5. `entrypoint.sh` ejecuta el `CMD` real (`slapd -u openldap -g openldap`),
   que escucha en `ldap:///`, puerto 389.

Todos estos pasos son idempotentes: si el container se reinicia, `setup`
detecta lo que ya existe y no lo vuelve a tocar.

## Healthcheck

La imagen trae un `HEALTHCHECK` que corre `/usr/local/bin/ldap_ready`
(una búsqueda anónima contra el root DSE por `ldap://`). Para Kubernetes,
usar `/usr/local/bin/ldap_alive` (liveness: sólo chequea que el proceso
esté vivo) y `/usr/local/bin/ldap_ready` (readiness) como probes
separados, en vez del `HEALTHCHECK` de Docker.

## Administración: add_ldap_user / add_ldap_group

```
docker exec -ti <container> add_ldap_user -c "John Doe" -s Doe -u jdoe -e jdoe@example.org
```
crea `uid=jdoe,ou=People,<domain>`. Cualquier opción que falte se pide
interactivamente.

```
docker exec -ti <container> add_ldap_group -c developers -m "uid=jdoe,ou=People,<domain>"
```
crea `cn=developers,ou=Group,<domain>` como `groupOfNames`. `-m` se puede
repetir para varios miembros; si no se pasa ninguno, se usa el DN del
administrador del dominio como miembro placeholder (`groupOfNames`
requiere al menos uno).

## Backup, restore, migración

`ldap_backup` exporta con `slapcat` `cn=config` (`0.ldif`) y cada base
mdb (`<n>.ldif`) a `/var/backups/ldap`. No requiere contraseña y se puede
correr con `slapd` levantado. Si falla alguna base, los LDIFs del backup
anterior quedan intactos; si termina bien, reemplaza el set completo.

`ldap_backup --stdout` hace lo mismo y además escribe los LDIFs como tar
en stdout (los mensajes van a stderr). Sirve para guardar el backup
afuera del container con un solo comando:

```
docker exec ldap ldap_backup --stdout > ldap-backup.tar
```

y como backup command de k8up, en las annotations del pod:

```
k8up.io/backupcommand: /usr/local/sbin/ldap_backup --stdout
k8up.io/file-extension: .tar
```

`ldap_restore` requiere `LDAP_DOMAIN` seteada. Los archivos de backup
(`*.ldif`, `*.tar.gz`) quedan en `/var/backups/ldap` con permisos `600`,
porque contienen hashes de contraseñas. `ldap_restore` se niega a correr
si `slapd` sigue corriendo en el container, ya que el restore borra y
reescribe los directorios que `slapd` tiene abiertos.

### Ejemplo: migrar datos entre hosts

```
# En el host origen: generar el backup y copiarlo afuera del container
docker exec ldap ldap_backup
docker cp ldap:/var/backups/ldap ./ldap_backup
# copiar ./ldap_backup al host destino (scp, rsync, etc.)

# En el host destino: crear el container con los volúmenes montados pero
# sin arrancar slapd (ldap_restore lo requiere detenido)
docker run --rm -ti --entrypoint /bin/bash \
  -v ldap_backups:/var/backups/ldap \
  -v ldap_schema:/etc/ldap/schema \
  -v ldap_config:/etc/ldap/slapd.d \
  -v ldap_data:/var/lib/ldap \
  --name ldap_restore \
  eumau/openldap

# en otra terminal, copiar el backup adentro del container
docker cp ./ldap_backup/. ldap_restore:/var/backups/ldap/

# de vuelta en el container
root@ldap_restore:/# ldap_restore
```
