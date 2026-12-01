import androidx.compose.material3.Button
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember

class LookUpReservationCapability

@Composable
fun StatusCard(message: String, capability: LookUpReservationCapability, check: (LookUpReservationCapability) -> Unit) {
    val onClick = remember(message) { { check(capability) } }
    Text(message)
    Button(onClick = onClick) { Text("状況を照会する") }
}
