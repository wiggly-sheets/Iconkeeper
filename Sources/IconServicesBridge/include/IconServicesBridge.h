#ifndef IconServicesBridge_h
#define IconServicesBridge_h
#include <stddef.h>
char *isc_copy_bundle_icon_digest(const char *path);
char *isc_copy_bundle_id_icon_digest(const char *bundle_id);
char *isc_copy_store_unit_uuid(const void *bytes, size_t len);
int isc_warm_icon_records(const char *path);
char *isc_copy_appearance_descriptor_digests(void);
char *isc_copy_appearance_signature(void);
void isc_free(char *p);
#endif
