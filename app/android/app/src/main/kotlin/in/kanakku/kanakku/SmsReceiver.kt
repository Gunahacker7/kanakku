package `in`.kanakku.kanakku

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.provider.Telephony
import android.telephony.SmsMessage

/**
 * Captures incoming SMS live (even when the app is closed) into the
 * store — but only finance-plausible ones (v1.0.4, audit F2). Before
 * this, every SMS the phone received, OTPs and personal messages
 * included, was archived verbatim.
 */
class SmsReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Telephony.Sms.Intents.SMS_RECEIVED_ACTION) return
        // v1.3: a long bank alert arrives as several PDUs from the
        // same sender. The parts are concatenated (in broadcast
        // order) into ONE message before filtering — before this,
        // each fragment was archived separately and the parser
        // dropped the ones lacking an amount or a verb, losing the
        // transaction.
        val bySender = LinkedHashMap<String, MutableList<SmsMessage>>()
        for (msg in Telephony.Sms.Intents.getMessagesFromIntent(intent)) {
            bySender.getOrPut(msg.originatingAddress ?: "") { mutableListOf() }
                .add(msg)
        }
        for ((sender, parts) in bySender) {
            val body = parts.joinToString("") { it.messageBody ?: "" }
            if (!FinanceFilter.keepSms(sender, body)) continue
            CaptureStore.appendSms(context, sender, body, parts.first().timestampMillis)
        }
    }
}
