import uuid
from django.contrib.auth import get_user_model
from django.test import TestCase
from file_manager.models import ManagedFile, ManagedFileBusinessRelation
from file_manager.business_access import user_can_access_business
from file_manager.business_relations import files_for_business, files_for_businesses


class OwnerAttachmentTests(TestCase):
    def test_same_business_id_does_not_expose_another_users_files(self):
        User = get_user_model()
        owner = User.objects.create_user(username='owner')
        other = User.objects.create_user(username='other')
        for user in [owner, other]:
            file = ManagedFile.objects.create(user=user, file_uuid=uuid.uuid4(), original_name='photo.jpg')
            ManagedFileBusinessRelation.objects.create(user=user, file=file, business_type='diary', business_id='shared-id')
        self.assertTrue(user_can_access_business(owner, 'diary', 'shared-id'))
        self.assertEqual(list(files_for_business(owner, 'diary', 'shared-id').values_list('user_id', flat=True)), [owner.id])
        self.assertEqual(list(files_for_businesses(owner, [('diary', ['shared-id'])]).values_list('user_id', flat=True)), [owner.id])
        owner.managed_files.update(is_deleted=True)
        self.assertFalse(user_can_access_business(owner, 'diary', 'shared-id'))

    def test_registration_retry_reuses_one_immutable_uuid(self):
        from rest_framework.test import APIClient

        api = APIClient()
        owner = get_user_model().objects.create_user(username="uploader")
        api.force_authenticate(owner)
        packet = dict(file_uuid=str(uuid.uuid4()), original_name="photo.jpg", file_size=12,
                      mime_type="image/jpeg", object_key="attachments/photo.jpg",
                      business_type="diary", business_id="day1")

        def register(**overrides):
            return api.post("/api/v1/files/register/", {**packet, **overrides}, format="json")

        first = register()
        self.assertEqual(first.status_code, 201)
        self.assertEqual(first.json()["data"], register().json()["data"])
        self.assertEqual(register(file_size=13).status_code, 409)
        self.assertEqual(register(file_uuid="invalid").status_code, 400)
        api.force_authenticate(get_user_model().objects.create_user(username="other"))
        self.assertEqual(register().status_code, 409)
        self.assertEqual(ManagedFile.objects.count(), 1)
        self.assertEqual(ManagedFileBusinessRelation.objects.count(), 1)
        api.force_authenticate(owner)
        ManagedFile.objects.get().soft_delete()
        self.assertEqual(register().status_code, 409)
