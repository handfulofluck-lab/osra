locals {
  staging_whatsapp_enabled = var.environment == "staging" && var.staging_whatsapp != null
  staging_whatsapp_region  = "eu-central-1"
}

resource "aws_iam_role_policy" "staging_api_whatsapp" {
  count = local.staging_whatsapp_enabled ? 1 : 0

  name = "StagingWhatsAppOtp"
  role = data.aws_iam_role.staging_api_task[0].name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = "social-messaging:SendWhatsAppMessage"
      # AWS returns the resource ID without the API phone-number-id- prefix in the phone ARN.
      Resource = "arn:aws:social-messaging:${local.staging_whatsapp_region}:${local.staging_api_account_id}:phone-number-id/${trimprefix(var.staging_whatsapp.phone_number_id, "phone-number-id-")}"
      Condition = {
        StringEquals = { "aws:RequestedRegion" = local.staging_whatsapp_region }
      }
    }]
  })
}
