package com.artifact.facsimile

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp

/**
 * The add sheet, over the roll, when a link to a person is opened (or ADD
 * SENDER is chosen): the name in an editable field, the handle under it in
 * small type, and two actions. ADD saves the person; FAX saves them and opens
 * the compose sheet addressed to them.
 */
@Composable
fun AddPersonSheet(
    link: DeepLink,
    saved: Person?,
    onAdd: (Person) -> Unit,
    onFax: (Person) -> Unit,
    onCancel: () -> Unit,
) {
    var name by remember(link) { mutableStateOf(link.name ?: saved?.name.orEmpty()) }
    BackHandler(onBack = onCancel)
    fun person() = Person(link.handle, name.trim().take(DeepLink.NAME_LIMIT).ifEmpty { null })

    Column(
        Modifier.fillMaxSize().background(MaterialTheme.colorScheme.background).statusBarsPadding().navigationBarsPadding().imePadding(),
    ) {
        SheetBar(title = "ADD", leading = "CANCEL" to onCancel, trailing = null)
        OutlinedTextField(
            value = name,
            onValueChange = { name = it.take(DeepLink.NAME_LIMIT) },
            label = { Text("NAME") },
            singleLine = true,
            keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Characters),
            modifier = Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = 16.dp),
        )
        Text(
            link.handle,
            style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.secondary,
            modifier = Modifier.padding(horizontal = 20.dp, vertical = 6.dp),
        )
        Row(
            Modifier.fillMaxWidth().padding(16.dp),
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            OutlinedButton(onClick = { onAdd(person()) }, modifier = Modifier.weight(1f)) { Text("ADD") }
            Button(
                onClick = { onFax(person()) },
                colors = ButtonDefaults.buttonColors(containerColor = Palette.ink, contentColor = Palette.paper),
                modifier = Modifier.weight(1f),
            ) { Text("FAX") }
        }
    }
}
