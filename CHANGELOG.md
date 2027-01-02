# Changelog

## [0.41.2](https://github.com/Einlanzerous/argosy/compare/v0.41.1...v0.41.2) (2027-01-02)


### Bug Fixes

* **player:** restart a copy the browser cannot buffer as a re-encode (ARGY-355) ([#350](https://github.com/Einlanzerous/argosy/issues/350)) ([27f68fa](https://github.com/Einlanzerous/argosy/commit/27f68faddc83e5d3f4bdd2041cd8fc88a2e7db1a))

## [0.41.1](https://github.com/Einlanzerous/argosy/compare/v0.41.0...v0.41.1) (2027-01-01)


### Bug Fixes

* **library:** leave files that are still being copied for a later sweep (ARGY-354) ([#349](https://github.com/Einlanzerous/argosy/issues/349)) ([6b34b22](https://github.com/Einlanzerous/argosy/commit/6b34b2216f6b6de759154d9adc9cdb37f855909f))
* **mobile:** keep offline positions recorded while the queue file is being read (ARGY-353) ([#345](https://github.com/Einlanzerous/argosy/issues/345)) ([e97c3f8](https://github.com/Einlanzerous/argosy/commit/e97c3f882e8904400f5713ab51522eb61b8f1580))
* **transcode:** play sources that have no audio track (ARGY-345) ([#346](https://github.com/Einlanzerous/argosy/issues/346)) ([72b502a](https://github.com/Einlanzerous/argosy/commit/72b502a7f336c66fae8ac6e78fddab1f357240ab))
* **web:** record the place at load and decide when another device moved it (ARGY-296) ([#343](https://github.com/Einlanzerous/argosy/issues/343)) ([de6c172](https://github.com/Einlanzerous/argosy/commit/de6c172a52accc584a6def341b4b31f0f9b0c367))
* **web:** stay paused when a skip restarts the stream (ARGY-323) ([#348](https://github.com/Einlanzerous/argosy/issues/348)) ([34894c9](https://github.com/Einlanzerous/argosy/commit/34894c90c587821c7d351ac29943618f11ea9795))

## [0.41.0](https://github.com/Einlanzerous/argosy/compare/v0.40.1...v0.41.0) (2026-12-30)


### Features

* **mobile:** notice when the connection is back and reload what failed (ARGY-349) ([#341](https://github.com/Einlanzerous/argosy/issues/341)) ([8b2a05d](https://github.com/Einlanzerous/argosy/commit/8b2a05d471e824cea2c2a98064f7805972314b69))
* **transcode:** optional quality levels that force a capped single-rung re-encode (ARGY-235) ([#336](https://github.com/Einlanzerous/argosy/issues/336)) ([ad1747b](https://github.com/Einlanzerous/argosy/commit/ad1747b96fde0a6ae30a98c717661dd8c7236d92))


### Bug Fixes

* **mobile:** limit how long a request may stay silent, and say when the server could not be reached (ARGY-348) ([#339](https://github.com/Einlanzerous/argosy/issues/339)) ([8ab3664](https://github.com/Einlanzerous/argosy/commit/8ab3664583d0afa7531ba17acd17589c3a4b3704))
* **mobile:** no hidden re-tries on the four screens with a Retry button; Retry shows the loading state (ARGY-351) ([#342](https://github.com/Einlanzerous/argosy/issues/342)) ([1aea0bc](https://github.com/Einlanzerous/argosy/commit/1aea0bc3426d838dd633a39ed361d0bba71641b5))
* **mobile:** open on a saved sign-in and check the session in the background (ARGY-350) ([#340](https://github.com/Einlanzerous/argosy/issues/340)) ([55da339](https://github.com/Einlanzerous/argosy/commit/55da339291c7ba78e92dc7a3be52fcf0491f0fd8))

## [0.40.1](https://github.com/Einlanzerous/argosy/compare/v0.40.0...v0.40.1) (2026-12-30)


### Bug Fixes

* **mobile:** drop the previous profile's data on a profile switch (ARGY-342) ([#333](https://github.com/Einlanzerous/argosy/issues/333)) ([ff6654b](https://github.com/Einlanzerous/argosy/commit/ff6654b7c5166877c3420daa2a5de96f3d4ba5c2))
* **mobile:** send offline progress only as the profile it was recorded under (ARGY-343) ([#334](https://github.com/Einlanzerous/argosy/issues/334)) ([e77d91b](https://github.com/Einlanzerous/argosy/commit/e77d91b73452229be9176a19833937d46e22491c))
* **player:** Retry on a stowed title reopens the local file (ARGY-336) ([#332](https://github.com/Einlanzerous/argosy/issues/332)) ([3481817](https://github.com/Einlanzerous/argosy/commit/34818175bd3eafde2e99103ed6773f335f38f4ee))

## [0.40.0](https://github.com/Einlanzerous/argosy/compare/v0.39.1...v0.40.0) (2026-12-30)


### Features

* **player:** queue stall reports and send them later with their time and network (ARGY-331) ([#328](https://github.com/Einlanzerous/argosy/issues/328)) ([65241ef](https://github.com/Einlanzerous/argosy/commit/65241ef479cef8a8ace922d3c97a13d32e3e0838))


### Bug Fixes

* **mobile:** keep offline watch progress when sending fails on the connection (ARGY-335) ([#329](https://github.com/Einlanzerous/argosy/issues/329)) ([b741521](https://github.com/Einlanzerous/argosy/commit/b741521d440a06b6ee37c2c12544bc7c6a94b113))
* **player:** never start at 0:00 when the saved position cannot be read (ARGY-334) ([#330](https://github.com/Einlanzerous/argosy/issues/330)) ([d8a6394](https://github.com/Einlanzerous/argosy/commit/d8a6394bcbf438861680660cbb37f3d72d3bd005))

## [0.39.1](https://github.com/Einlanzerous/argosy/compare/v0.39.0...v0.39.1) (2026-11-23)


### Bug Fixes

* **web:** frontend quality pass: Firefox 160 floor, motion, focus, modals (ARGY-326) ([#326](https://github.com/Einlanzerous/argosy/issues/326)) ([adddda0](https://github.com/Einlanzerous/argosy/commit/adddda0303da682e0ba20a4988a590e9b8548d2a))

## [0.39.0](https://github.com/Einlanzerous/argosy/compare/v0.38.4...v0.39.0) (2026-11-22)


### Features

* **auth:** scoped service token and count-only sessions summary route (ARGY-325) ([#324](https://github.com/Einlanzerous/argosy/issues/324)) ([30bec10](https://github.com/Einlanzerous/argosy/commit/30bec10a31117876331bbf69000d4b4eaa10d221))

## [0.38.4](https://github.com/Einlanzerous/argosy/compare/v0.38.3...v0.38.4) (2026-11-20)


### Bug Fixes

* **detail:** resume the series where home does (ARGY-320) ([#319](https://github.com/Einlanzerous/argosy/issues/319)) ([3f50a75](https://github.com/Einlanzerous/argosy/commit/3f50a7582cc7ce38ee438115a68acb40fb2a8460))
* **library:** a season or series unwatch clears saved positions (ARGY-322) ([#321](https://github.com/Einlanzerous/argosy/issues/321)) ([075414b](https://github.com/Einlanzerous/argosy/commit/075414b80c99cbd0ca6c71dbbcf1684e00f7fe30))
* **player:** a skip while paused stays paused across a restart (ARGY-318) ([#322](https://github.com/Einlanzerous/argosy/issues/322)) ([50fd067](https://github.com/Einlanzerous/argosy/commit/50fd0670784a5ff8f4ee98b770111516f74b95c2))
* **web:** resume the series where home does (ARGY-321) ([#320](https://github.com/Einlanzerous/argosy/issues/320)) ([89b513e](https://github.com/Einlanzerous/argosy/commit/89b513e39bce9eb74ba4a0f6960b44c02f7b8dbf))

## [0.38.3](https://github.com/Einlanzerous/argosy/compare/v0.38.2...v0.38.3) (2026-11-19)


### Bug Fixes

* **transcode:** gate the audio copy on every mapped track, not the first (ARGY-319) ([#317](https://github.com/Einlanzerous/argosy/issues/317)) ([0918fc6](https://github.com/Einlanzerous/argosy/commit/0918fc69a2713bb40d3a50345b72740700a37a7d))

## [0.38.2](https://github.com/Einlanzerous/argosy/compare/v0.38.1...v0.38.2) (2026-11-18)


### Bug Fixes

* **mobile:** a media-button pause during a rebuffer pauses instead of resuming (ARGY-317) ([#314](https://github.com/Einlanzerous/argosy/issues/314)) ([ef04505](https://github.com/Einlanzerous/argosy/commit/ef04505ab9679d94fd79690b1b925ea8e278fe64))
* **player:** clear the plugin's stale seek target after a transcode restart (ARGY-316) ([#315](https://github.com/Einlanzerous/argosy/issues/315)) ([79d657a](https://github.com/Einlanzerous/argosy/commit/79d657a631f1c19c93588cfb27031726544025d5))

## [0.38.1](https://github.com/Einlanzerous/argosy/compare/v0.38.0...v0.38.1) (2026-11-18)


### Bug Fixes

* **mobile:** resume after a rebuffer instead of staying paused (ARGY-314) ([#312](https://github.com/Einlanzerous/argosy/issues/312)) ([73b7e8b](https://github.com/Einlanzerous/argosy/commit/73b7e8bc49cf0028d6d458a6f2ce0f7510b5ed46))

## [0.38.0](https://github.com/Einlanzerous/argosy/compare/v0.37.1...v0.38.0) (2026-11-18)


### Features

* **player:** report rebuffer stalls to the server and log them (ARGY-313) ([#310](https://github.com/Einlanzerous/argosy/issues/310)) ([25e6f76](https://github.com/Einlanzerous/argosy/commit/25e6f768ac7e165e7fcb52097bca271a6a53b9c1))

## [0.37.1](https://github.com/Einlanzerous/argosy/compare/v0.37.0...v0.37.1) (2026-11-17)


### Bug Fixes

* **mobile:** full-bleed expanded detail, larger season title, film actions like series (ARGY-311) ([#308](https://github.com/Einlanzerous/argosy/issues/308)) ([2920ac8](https://github.com/Einlanzerous/argosy/commit/2920ac89b8e9a1044c7fc22d3c76c6968170c5eb))

## [0.37.0](https://github.com/Einlanzerous/argosy/compare/v0.36.2...v0.37.0) (2026-11-17)


### Features

* **mobile:** folded/unfolded layouts for Bridge, Manifest and Series (ARGY-308) ([#307](https://github.com/Einlanzerous/argosy/issues/307)) ([9db0b31](https://github.com/Einlanzerous/argosy/commit/9db0b3184e6463d1e7e24bbbd15d254cc35c19fb))


### Bug Fixes

* **detail:** treat an unknown year as absent, not 0 (ARGY-309) ([#306](https://github.com/Einlanzerous/argosy/issues/306)) ([42a589d](https://github.com/Einlanzerous/argosy/commit/42a589d73735de551b096216b85361371f59ca3b))
* **library:** On Deck follows the most recent episode, not the furthest (ARGY-306) ([#304](https://github.com/Einlanzerous/argosy/issues/304)) ([f72fe89](https://github.com/Einlanzerous/argosy/commit/f72fe89447ede581ad727259bbd23784ae2c7a0d))

## [0.36.2](https://github.com/Einlanzerous/argosy/compare/v0.36.1...v0.36.2) (2026-11-17)


### Bug Fixes

* **mobile:** refresh progress on app resume and other devices' updates (ARGY-291) ([#302](https://github.com/Einlanzerous/argosy/issues/302)) ([66cb6b3](https://github.com/Einlanzerous/argosy/commit/66cb6b3cf41e2fb21d4cd13337eef9ee005ce187))
* **web:** never write a stale place on unmount or while a place hold is set (ARGY-295) ([#300](https://github.com/Einlanzerous/argosy/issues/300)) ([8cac2e7](https://github.com/Einlanzerous/argosy/commit/8cac2e7330b90714f721391b861f198ca2eb6ada))

## [0.36.1](https://github.com/Einlanzerous/argosy/compare/v0.36.0...v0.36.1) (2026-11-04)


### Bug Fixes

* **mobile:** don't auto-enter PiP while paused (ARGY-292) ([#297](https://github.com/Einlanzerous/argosy/issues/297)) ([e2b01b2](https://github.com/Einlanzerous/argosy/commit/e2b01b25deef8850e93c245b3de6a673984299c9))

## [0.36.0](https://github.com/Einlanzerous/argosy/compare/v0.35.2...v0.36.0) (2026-11-02)


### Features

* **web:** refresh progress on Beacon events and focus (ARGY-290) ([#295](https://github.com/Einlanzerous/argosy/issues/295)) ([b41d292](https://github.com/Einlanzerous/argosy/commit/b41d29295a29f0e685998eed937b986de88b6252))


### Bug Fixes

* **web:** keep fullscreen across auto-advance (ARGY-287) ([#294](https://github.com/Einlanzerous/argosy/issues/294)) ([7aefeb6](https://github.com/Einlanzerous/argosy/commit/7aefeb62e7f3154bbc2678cc25b242b757daa32e))

## [0.35.2](https://github.com/Einlanzerous/argosy/compare/v0.35.1...v0.35.2) (2026-11-02)


### Bug Fixes

* **player:** paused keepalive no longer overwrites newer progress (ARGY-289) ([#291](https://github.com/Einlanzerous/argosy/issues/291)) ([eee3b7a](https://github.com/Einlanzerous/argosy/commit/eee3b7a313cc81de1ad35234e16102db16b63090))

## [0.35.1](https://github.com/Einlanzerous/argosy/compare/v0.35.0...v0.35.1) (2026-10-31)


### Bug Fixes

* **subtitle:** repair ffmpeg's WebVTT so typeset ASS tracks load on Android (ARGY-286) ([#289](https://github.com/Einlanzerous/argosy/issues/289)) ([92a07d9](https://github.com/Einlanzerous/argosy/commit/92a07d951cd9233ede2fb06853ebad6560ae9310))

## [0.35.0](https://github.com/Einlanzerous/argosy/compare/v0.34.0...v0.35.0) (2026-10-28)


### Features

* **api:** carry the planned rung set on TranscodeSession (ARGY-282) ([#285](https://github.com/Einlanzerous/argosy/issues/285)) ([ecdc344](https://github.com/Einlanzerous/argosy/commit/ecdc3447a3a47176e3e70afb2bf40c6bbad976a2))


### Bug Fixes

* **mobile:** auto-hide the player controls after playback starts (ARGY-280) ([#284](https://github.com/Einlanzerous/argosy/issues/284)) ([907766a](https://github.com/Einlanzerous/argosy/commit/907766a7ab51733c188be993c60396058b36928d))
* **mobile:** give the player error overlay a scrim and a filled Retry (ARGY-284) ([#288](https://github.com/Einlanzerous/argosy/issues/288)) ([a4be246](https://github.com/Einlanzerous/argosy/commit/a4be246cb12a011c7180a73351c67f622e27b359))
* **mobile:** keep a failed restart from walking the playhead out of the episode (ARGY-283) ([#286](https://github.com/Einlanzerous/argosy/issues/286)) ([664e1da](https://github.com/Einlanzerous/argosy/commit/664e1da89ff3769647e44a4381b4f359fbcef583))

## [0.34.0](https://github.com/Einlanzerous/argosy/compare/v0.33.3...v0.34.0) (2026-10-27)


### Features

* **mobile:** send hevcHardware and the TV display mode height with every transcode start (ARGY-275) ([#281](https://github.com/Einlanzerous/argosy/issues/281)) ([6d7fc24](https://github.com/Einlanzerous/argosy/commit/6d7fc24aeb543b5dd110284d427034eeedd46c24))
* **transcode:** shape the ladder from minHeight/maxHeight hints and key sessions on the effective rung set (ARGY-276) ([#280](https://github.com/Einlanzerous/argosy/issues/280)) ([cba3fa1](https://github.com/Einlanzerous/argosy/commit/cba3fa1298d028d0b9c493a624055a75e0f95f12))

## [0.33.3](https://github.com/Einlanzerous/argosy/compare/v0.33.2...v0.33.3) (2026-10-25)


### Bug Fixes

* **mobile:** strip the plugin's BOOT_COMPLETED receiver from the merged manifest (ARGY-272) ([#277](https://github.com/Einlanzerous/argosy/issues/277)) ([ad923ad](https://github.com/Einlanzerous/argosy/commit/ad923ad1a460e622a9cf5f1264e626225177f8c4))

## [0.33.2](https://github.com/Einlanzerous/argosy/compare/v0.33.1...v0.33.2) (2026-10-25)


### Bug Fixes

* **mobile:** refresh detail watched state when the player pops (ARGY-266) ([#275](https://github.com/Einlanzerous/argosy/issues/275)) ([2c50353](https://github.com/Einlanzerous/argosy/commit/2c503534288e2d69d84a669f814d4f175065f987))

## [0.33.1](https://github.com/Einlanzerous/argosy/compare/v0.33.0...v0.33.1) (2026-10-25)


### Bug Fixes

* **mobile:** keep PiP handlers and auto-enter alive across an episode auto-advance (ARGY-265) ([#272](https://github.com/Einlanzerous/argosy/issues/272)) ([3e56992](https://github.com/Einlanzerous/argosy/commit/3e56992238c38519ae6ab2d1dbd1deb760d1c5f8))
* **player:** retry the next-episode lookup so a transient failure at start can't disable Up Next (ARGY-264) ([#273](https://github.com/Einlanzerous/argosy/issues/273)) ([d50db43](https://github.com/Einlanzerous/argosy/commit/d50db43db564854dc6f8dcf42e258b94bf5feae3))

## [0.33.0](https://github.com/Einlanzerous/argosy/compare/v0.32.0...v0.33.0) (2026-10-25)


### Features

* **fleet:** identify the client build on every request and log device, account and version (ARGY-262) ([#269](https://github.com/Einlanzerous/argosy/issues/269)) ([62cd2ac](https://github.com/Einlanzerous/argosy/commit/62cd2ac3385c054c94ef053caa86ccebdd3bef10))
* **player:** hold the Up Next countdown after a manual seek (ARGY-261) ([#270](https://github.com/Einlanzerous/argosy/issues/270)) ([79e482c](https://github.com/Einlanzerous/argosy/commit/79e482c8a44c47bfc553981ef23d1067c1f23c23))


### Bug Fixes

* **player:** serialise transcode restarts so rapid seeks can't race (ARGY-260) ([#268](https://github.com/Einlanzerous/argosy/issues/268)) ([4a11129](https://github.com/Einlanzerous/argosy/commit/4a11129aa44e0572742e33ec0bbc9fd759a178ae))

## [0.32.0](https://github.com/Einlanzerous/argosy/compare/v0.31.1...v0.32.0) (2026-10-23)


### Features

* **detail:** show per-episode ratings on phone and TV (ARGY-256) ([#263](https://github.com/Einlanzerous/argosy/issues/263)) ([a4bea1f](https://github.com/Einlanzerous/argosy/commit/a4bea1fd9ec2a5947a3f8258cb4cbdab26f562c7))
* **tv:** mark episodes and movies watched or unwatched (ARGY-257) ([#265](https://github.com/Einlanzerous/argosy/issues/265)) ([d6b9362](https://github.com/Einlanzerous/argosy/commit/d6b9362f4ff5d76a0b31db6bf3bc9d1fa8bd54f3))


### Bug Fixes

* cross-client parity batch (ARGY-259) ([#262](https://github.com/Einlanzerous/argosy/issues/262)) ([ac510ed](https://github.com/Einlanzerous/argosy/commit/ac510edac122413bb57d5dba0ecee6a4d767e546))
* **mobile:** show an error, not an empty grid, when a Library request fails (ARGY-251) ([#264](https://github.com/Einlanzerous/argosy/issues/264)) ([4ff5e9e](https://github.com/Einlanzerous/argosy/commit/4ff5e9e5f9779d915455a8a1b27e23a2051076c5))

## [0.31.1](https://github.com/Einlanzerous/argosy/compare/v0.31.0...v0.31.1) (2026-10-22)


### Bug Fixes

* **ci:** upload the AAB once and assign it to internal and alpha (ARGY-250) ([#259](https://github.com/Einlanzerous/argosy/issues/259)) ([64089c7](https://github.com/Einlanzerous/argosy/commit/64089c77926a201921da9b5e3fc26d825c9ee7f4))

## [0.31.0](https://github.com/Einlanzerous/argosy/compare/v0.30.0...v0.31.0) (2026-10-22)


### Features

* **mobile:** show the app version at the bottom of Settings (ARGY-249) ([#256](https://github.com/Einlanzerous/argosy/issues/256)) ([2c100e7](https://github.com/Einlanzerous/argosy/commit/2c100e7754a3da0e945f0a661f36b1f483fec727))

## [0.30.0](https://github.com/Einlanzerous/argosy/compare/v0.29.5...v0.30.0) (2026-10-22)


### Features

* **player:** give audio its own button on phone and TV (ARGY-248) ([#255](https://github.com/Einlanzerous/argosy/issues/255)) ([53091f1](https://github.com/Einlanzerous/argosy/commit/53091f1d2708f9c2c74fd1a7148b60b9b0ae6a42))


### Bug Fixes

* **mobile:** clear wrong-password message, show-password toggle, email sign-in button (ARGY-247) ([#253](https://github.com/Einlanzerous/argosy/issues/253)) ([4ad613c](https://github.com/Einlanzerous/argosy/commit/4ad613cbf0aa957e6a8ca1d92a5a64363e859d46))

## [0.29.5](https://github.com/Einlanzerous/argosy/compare/v0.29.4...v0.29.5) (2026-10-16)


### Bug Fixes

* **transcode:** memoize Ballast Stats() behind a 5s TTL (ARGY-197) ([#251](https://github.com/Einlanzerous/argosy/issues/251)) ([6d458c4](https://github.com/Einlanzerous/argosy/commit/6d458c421b79b00b815b4725fd2f8673eb364ed4))

## [0.29.4](https://github.com/Einlanzerous/argosy/compare/v0.29.3...v0.29.4) (2026-09-15)


### Bug Fixes

* **library:** keep an item's id when its file is replaced (ARGY-238) ([#249](https://github.com/Einlanzerous/argosy/issues/249)) ([1c594af](https://github.com/Einlanzerous/argosy/commit/1c594aff61864b627b5c8472808fe5692caa2e90))

## [0.29.3](https://github.com/Einlanzerous/argosy/compare/v0.29.2...v0.29.3) (2026-09-14)


### Bug Fixes

* **player:** keep a paused mobile session alive and recover a reaped one (ARGY-239) ([#247](https://github.com/Einlanzerous/argosy/issues/247)) ([bea126b](https://github.com/Einlanzerous/argosy/commit/bea126b4e0405af3c1ecbe702b7c1125cfc22472))

## [0.29.2](https://github.com/Einlanzerous/argosy/compare/v0.29.1...v0.29.2) (2026-09-14)


### Bug Fixes

* **mobile:** retry transient stow failures and keep the ones that stick (ARGY-231) ([#243](https://github.com/Einlanzerous/argosy/issues/243)) ([5fe054f](https://github.com/Einlanzerous/argosy/commit/5fe054fe1c83d708352c50665df3d98dda89bf41))
* **web:** show an error instead of an empty hold when the catalog request fails (ARGY-237) ([#245](https://github.com/Einlanzerous/argosy/issues/245)) ([2b5e30d](https://github.com/Einlanzerous/argosy/commit/2b5e30d70439e7b4fa120acd68ba7b290bbae72f))

## [0.29.1](https://github.com/Einlanzerous/argosy/compare/v0.29.0...v0.29.1) (2026-09-08)


### Bug Fixes

* **mobile:** pin the plugin's duration to the session length so seeks don't finish a transcode (ARGY-230) ([#240](https://github.com/Einlanzerous/argosy/issues/240)) ([f669f18](https://github.com/Einlanzerous/argosy/commit/f669f186fa564c57327ecf2bbc943f6c4660b17b))

## [0.29.0](https://github.com/Einlanzerous/argosy/compare/v0.28.1...v0.29.0) (2026-09-06)


### Features

* **mobile:** stow a whole season in one tap (ARGY-229) ([#239](https://github.com/Einlanzerous/argosy/issues/239)) ([5194f6f](https://github.com/Einlanzerous/argosy/commit/5194f6f7a947e4b900ff69e1f53700d3ed4aa180))


### Bug Fixes

* **transcode:** pin HLS media playlists to start at 0, not the live edge (ARGY-228) ([#237](https://github.com/Einlanzerous/argosy/issues/237)) ([45759f8](https://github.com/Einlanzerous/argosy/commit/45759f8afb9e503095c1137541b841d450278692))

## [0.28.1](https://github.com/Einlanzerous/argosy/compare/v0.28.0...v0.28.1) (2026-09-04)


### Bug Fixes

* **metadata:** translate the provider's season numbering onto ours (ARGY-224) ([#236](https://github.com/Einlanzerous/argosy/issues/236)) ([fb859c5](https://github.com/Einlanzerous/argosy/commit/fb859c57193f186e8c21a132c69c1cb744d8be46))
* **mobile:** preserve caption position when the subtitle track changes (ARGY-208) ([#233](https://github.com/Einlanzerous/argosy/issues/233)) ([c3a40da](https://github.com/Einlanzerous/argosy/commit/c3a40da39650e37b2d6632df819d7471820431f2))
* **mobile:** probe HTTPS before assuming cleartext for a typed server address (ARGY-192) ([#234](https://github.com/Einlanzerous/argosy/issues/234)) ([7ca78b9](https://github.com/Einlanzerous/argosy/commit/7ca78b914d5ebee29f6f92e612270a776d6ff3de))

## [0.28.0](https://github.com/Einlanzerous/argosy/compare/v0.27.2...v0.28.0) (2026-08-28)


### Features

* **health:** give the container a healthcheck that can be seen to fail (ARGY-216) ([#230](https://github.com/Einlanzerous/argosy/issues/230)) ([34a0898](https://github.com/Einlanzerous/argosy/commit/34a0898c14dadb10600b1c9c783a93ffb5764859))
* **subtitle:** burn image subtitles into the video on request (ARGY-59) ([#232](https://github.com/Einlanzerous/argosy/issues/232)) ([3749e80](https://github.com/Einlanzerous/argosy/commit/3749e80d711ca35d2bff3a7f18648461dca876a6))

## [0.27.2](https://github.com/Einlanzerous/argosy/compare/v0.27.1...v0.27.2) (2026-08-27)


### Bug Fixes

* **transcode:** rebuild the hvcC for HEVC copies with in-band parameter sets (ARGY-222) ([#228](https://github.com/Einlanzerous/argosy/issues/228)) ([dda7350](https://github.com/Einlanzerous/argosy/commit/dda735026ba0bd9f9ad068b059086f3f1314a6be))

## [0.27.1](https://github.com/Einlanzerous/argosy/compare/v0.27.0...v0.27.1) (2026-08-27)


### Bug Fixes

* **player:** cap transcode recovery retries instead of trusting a signal (ARGY-223) ([#226](https://github.com/Einlanzerous/argosy/issues/226)) ([e5afbee](https://github.com/Einlanzerous/argosy/commit/e5afbee1e7bc161fcec9603a55c87326b9c738a5))

## [0.27.0](https://github.com/Einlanzerous/argosy/compare/v0.26.0...v0.27.0) (2026-08-26)


### Features

* **detail:** full-bleed hero for film and series, minus the duplicate poster (ARGY-214) ([#222](https://github.com/Einlanzerous/argosy/issues/222)) ([8845c6e](https://github.com/Einlanzerous/argosy/commit/8845c6e5f5eb65261821c450ebdf7f3d256370e2))


### Bug Fixes

* **player:** bound transcode recovery and stop it racing its own teardown (ARGY-220) ([#225](https://github.com/Einlanzerous/argosy/issues/225)) ([fd30fbc](https://github.com/Einlanzerous/argosy/commit/fd30fbc27130e314c70ecb7e0847795601428abc))
* **transcode:** declare CODECS for single-audio HEVC remuxes (ARGY-218) ([#224](https://github.com/Einlanzerous/argosy/issues/224)) ([cf9f481](https://github.com/Einlanzerous/argosy/commit/cf9f4818337ec1e2e5e53f2231b42e8cccf366f8))

## [0.26.0](https://github.com/Einlanzerous/argosy/compare/v0.25.1...v0.26.0) (2026-08-23)


### Features

* **auth:** id-keyed admin revoke + purge so Purser can offboard (ARGY-187) ([#214](https://github.com/Einlanzerous/argosy/issues/214)) ([6c32dda](https://github.com/Einlanzerous/argosy/commit/6c32dda2e4e649aa2a79efb719387c197c471c26))
* **health:** make /healthz speak the build-identity contract (ARGY-213) ([#221](https://github.com/Einlanzerous/argosy/issues/221)) ([fcc2717](https://github.com/Einlanzerous/argosy/commit/fcc2717884676cfaac41aab204602aa527bb7556))


### Bug Fixes

* **auth:** pay bcrypt's cost on an unknown email too (ARGY-195) ([#213](https://github.com/Einlanzerous/argosy/issues/213)) ([aac5343](https://github.com/Einlanzerous/argosy/commit/aac53438758c4d12438b499a2ac53c09d5cbf9b0))
* **auth:** stop the lifecycle guard test claiming an id another package owns (ARGY-211) ([#218](https://github.com/Einlanzerous/argosy/issues/218)) ([43f9de0](https://github.com/Einlanzerous/argosy/commit/43f9de0252e7faf438312af607b87b60c5d307fd))
* **ci:** publish semver image tags from the release run (SERV-125) ([#219](https://github.com/Einlanzerous/argosy/issues/219)) ([e32032a](https://github.com/Einlanzerous/argosy/commit/e32032af8c80328c53356aedba99700d323abe43))
* **ci:** trigger review on reopen, since a conflicting PR never fires opened (ARGY-186) ([#217](https://github.com/Einlanzerous/argosy/issues/217)) ([9604e9e](https://github.com/Einlanzerous/argosy/commit/9604e9e44a1f201823bf9e5cd5d03fa7fe9208ba))
* **server:** drain Beacon streams on shutdown (ARGY-194) ([#216](https://github.com/Einlanzerous/argosy/issues/216)) ([8ca3e31](https://github.com/Einlanzerous/argosy/commit/8ca3e31ddeff406d39a14b7c89d7ea7a1f6df431))

## [0.25.1](https://github.com/Einlanzerous/argosy/compare/v0.25.0...v0.25.1) (2026-08-17)


### Bug Fixes

* **ci:** wait out the encode before TestResetInterrupted returns (ARGY-205) ([#208](https://github.com/Einlanzerous/argosy/issues/208)) ([b50e9bc](https://github.com/Einlanzerous/argosy/commit/b50e9bc272cb8618650a47d95d030e53b0e35bf1))
* **player:** give the Up Next card a real countdown (ARGY-207) ([#210](https://github.com/Einlanzerous/argosy/issues/210)) ([c5439c8](https://github.com/Einlanzerous/argosy/commit/c5439c8851a4eda4fe7188a2f23b36d5a01a542f))

## [0.25.0](https://github.com/Einlanzerous/argosy/compare/v0.24.0...v0.25.0) (2026-08-15)


### Features

* **mobile:** stow downloads that survive leaving the app (ARGY-201) ([#204](https://github.com/Einlanzerous/argosy/issues/204)) ([b69f6d5](https://github.com/Einlanzerous/argosy/commit/b69f6d5a59fdb402c286d0b27429af231534fc5e))


### Bug Fixes

* **mobile:** release the transcode when the host activity dies (ARGY-190) ([#207](https://github.com/Einlanzerous/argosy/issues/207)) ([0f9f088](https://github.com/Einlanzerous/argosy/commit/0f9f088966745977a8a65ac811a18f5ce8b80685))

## [0.24.0](https://github.com/Einlanzerous/argosy/compare/v0.23.1...v0.24.0) (2026-08-14)


### Features

* **mobile:** install dev builds beside the Play build (ARGY-202) ([#202](https://github.com/Einlanzerous/argosy/issues/202)) ([09aeeff](https://github.com/Einlanzerous/argosy/commit/09aeeffcd82accdfda2c6bebc1545ae59e0b781e))
* **mobile:** Stow — offline downloads, passthrough or packaged (ARGY-49) ([#200](https://github.com/Einlanzerous/argosy/issues/200)) ([24caca1](https://github.com/Einlanzerous/argosy/commit/24caca1c28d2d8c80c624546fdc9450697eda369))


### Bug Fixes

* **ci:** reap orphaned processes in the dev container (ARGY-200) ([#201](https://github.com/Einlanzerous/argosy/issues/201)) ([4046152](https://github.com/Einlanzerous/argosy/commit/4046152ae784e334cd949368b7319fc2fc0199bd))

## [0.23.1](https://github.com/Einlanzerous/argosy/compare/v0.23.0...v0.23.1) (2026-08-11)


### Bug Fixes

* **mobile:** lock-screen media controls via MediaSession (ARGY-87) ([#199](https://github.com/Einlanzerous/argosy/issues/199)) ([a9f9fb6](https://github.com/Einlanzerous/argosy/commit/a9f9fb638378ee62d5294e74ab44da72b99ec3c6))
* **transcode:** ffmpeg 7.1.5 on trixie, VAAPI, functional probe (ARGY-183) ([#197](https://github.com/Einlanzerous/argosy/issues/197)) ([1a80f14](https://github.com/Einlanzerous/argosy/commit/1a80f1428f67513e1e5b8039e81340147517bdd1))

## [0.23.0](https://github.com/Einlanzerous/argosy/compare/v0.22.3...v0.23.0) (2026-08-08)


### Features

* **metadata:** adaptive TMDB throttling + per-sweep retry visibility (ARGY-170) ([#194](https://github.com/Einlanzerous/argosy/issues/194)) ([1983ccb](https://github.com/Einlanzerous/argosy/commit/1983ccb0b92359260bcc92804430707eae34d491))


### Bug Fixes

* **ci:** stop branches committing CI-owned graphify-out, pin graphify (ARGY-185) ([#195](https://github.com/Einlanzerous/argosy/issues/195)) ([d6bd043](https://github.com/Einlanzerous/argosy/commit/d6bd04321a4cd2b58a9c276a7c313dd45558f429))

## [0.22.3](https://github.com/Einlanzerous/argosy/compare/v0.22.2...v0.22.3) (2026-08-08)


### Bug Fixes

* **tv:** stop rails clipping the focus ring and skipping short rails (ARGY-184) ([#192](https://github.com/Einlanzerous/argosy/issues/192)) ([41b9338](https://github.com/Einlanzerous/argosy/commit/41b933833e415a2da8cce6da4af75031ec2cddb5))

## [0.22.2](https://github.com/Einlanzerous/argosy/compare/v0.22.1...v0.22.2) (2026-08-07)


### Bug Fixes

* **tv:** land Home's initial focus on the hero Resume action (ARGY-173) ([#190](https://github.com/Einlanzerous/argosy/issues/190)) ([4f3da8b](https://github.com/Einlanzerous/argosy/commit/4f3da8bd016556aca7fb1cc2f60d54e302a2e1b0))

## [0.22.1](https://github.com/Einlanzerous/argosy/compare/v0.22.0...v0.22.1) (2026-08-05)


### Bug Fixes

* **web:** give Continue Watching episode identity and let sampled items age out (ARGY-176, ARGY-182) ([#188](https://github.com/Einlanzerous/argosy/issues/188)) ([a87fe9e](https://github.com/Einlanzerous/argosy/commit/a87fe9e3ef58837068389a4996372e5c073ad632))

## [0.22.0](https://github.com/Einlanzerous/argosy/compare/v0.21.2...v0.22.0) (2026-08-05)


### Features

* adopt the fresh-context PR reviewer (ARGY-181) ([#185](https://github.com/Einlanzerous/argosy/issues/185)) ([73ef9a1](https://github.com/Einlanzerous/argosy/commit/73ef9a1e7af713a4b4bc884cf0e3165f1f24924f))


### Bug Fixes

* **transcode:** keep 10-bit HEVC when the client decodes it in hardware (ARGY-178) ([#187](https://github.com/Einlanzerous/argosy/issues/187)) ([fa01acd](https://github.com/Einlanzerous/argosy/commit/fa01acde5160ed664ae0338539a9498b011cdbcb))

## [0.21.2](https://github.com/Einlanzerous/argosy/compare/v0.21.1...v0.21.2) (2026-08-04)


### Bug Fixes

* **dev:** make :8097 serve a current SPA instead of a silently stale one (ARGY-180) ([#183](https://github.com/Einlanzerous/argosy/issues/183)) ([7f79ecd](https://github.com/Einlanzerous/argosy/commit/7f79ecd9b3c30653e474edded871ebfb59695088))
* **web:** open ABR at the top rung so 4K transcodes can reach 2160p (ARGY-177) ([#182](https://github.com/Einlanzerous/argosy/issues/182)) ([93f5453](https://github.com/Einlanzerous/argosy/commit/93f5453650fcba567887ecd60af3e48356eeb492))

## [0.21.1](https://github.com/Einlanzerous/argosy/compare/v0.21.0...v0.21.1) (2026-08-02)


### Bug Fixes

* **transcode:** serve a parseable HEVC codec string in HLS master playlists (ARGY-174) ([#180](https://github.com/Einlanzerous/argosy/issues/180)) ([07b1b09](https://github.com/Einlanzerous/argosy/commit/07b1b09199fe6d9965fd1efaf8fa98f556a2bb8d))

## [0.21.0](https://github.com/Einlanzerous/argosy/compare/v0.20.0...v0.21.0) (2026-07-27)


### Features

* **mobile:** brass watched badge + long-press toggle for episode rows (ARGY-122) ([#177](https://github.com/Einlanzerous/argosy/issues/177)) ([92e47bf](https://github.com/Einlanzerous/argosy/commit/92e47bf313ea1962726d73420d9ef5920940364c))


### Bug Fixes

* **web:** brass-themed thin scrollbars in Firefox (ARGY-172) ([#179](https://github.com/Einlanzerous/argosy/issues/179)) ([47d0b1e](https://github.com/Einlanzerous/argosy/commit/47d0b1e7a31fa0f3a137ef7dda414ba34621323f))

## [0.20.0](https://github.com/Einlanzerous/argosy/compare/v0.19.1...v0.20.0) (2026-07-26)


### Features

* **auth:** account lifecycle admin — owner-gated manage + audit log (ARGY-86) ([#176](https://github.com/Einlanzerous/argosy/issues/176)) ([398cc80](https://github.com/Einlanzerous/argosy/commit/398cc806de850c295659b95a8b8146a14f902215))
* **dev:** adopt graphify knowledge graph (ARGY-75) ([#175](https://github.com/Einlanzerous/argosy/issues/175)) ([e975571](https://github.com/Einlanzerous/argosy/commit/e975571417048dd04581b4162d08fe485e5650eb))
* **metadata:** TMDB rate limiting + 429 backoff/retry (ARGY-141) ([#174](https://github.com/Einlanzerous/argosy/issues/174)) ([8eaf330](https://github.com/Einlanzerous/argosy/commit/8eaf33043e27339c2ce5b56562bfd3cde272aa0c))


### Bug Fixes

* **web:** serve the SPA shell no-store and 404 stale chunks (ARGY-168) ([#171](https://github.com/Einlanzerous/argosy/issues/171)) ([03a424e](https://github.com/Einlanzerous/argosy/commit/03a424ee473d9a2f93656fc64c78a8800ad208fd))

## [0.19.1](https://github.com/Einlanzerous/argosy/compare/v0.19.0...v0.19.1) (2026-07-25)


### Bug Fixes

* **web:** make the top bar usable on phones (ARGY-166) ([#169](https://github.com/Einlanzerous/argosy/issues/169)) ([119c6f3](https://github.com/Einlanzerous/argosy/commit/119c6f3face73f48b560be3cf00782e860f05a84))

## [0.19.0](https://github.com/Einlanzerous/argosy/compare/v0.18.0...v0.19.0) (2026-07-25)


### Features

* **auth:** instance ownership so members browse the owner's catalog (ARGY-167) ([#167](https://github.com/Einlanzerous/argosy/issues/167)) ([1784443](https://github.com/Einlanzerous/argosy/commit/1784443d54eda83a0d914b017f1a14175ddeb2eb))

## [0.18.0](https://github.com/Einlanzerous/argosy/compare/v0.17.1...v0.18.0) (2026-07-25)


### Features

* **auth:** account lookup endpoint + existing account in create 409 (ARGY-163) ([#166](https://github.com/Einlanzerous/argosy/issues/166)) ([cd9a4ca](https://github.com/Einlanzerous/argosy/commit/cd9a4ca2234a03ccd55801dc523be4061cb6454a))


### Bug Fixes

* **web:** recover browser Back after deploys (ARGY-164) ([#164](https://github.com/Einlanzerous/argosy/issues/164)) ([bb1436e](https://github.com/Einlanzerous/argosy/commit/bb1436e789662a936003b62413180185c047b03f))

## [0.17.1](https://github.com/Einlanzerous/argosy/compare/v0.17.0...v0.17.1) (2026-07-24)


### Bug Fixes

* **web:** stable nav bar across pages; Browse uses shared logo+search (ARGY-162) ([#162](https://github.com/Einlanzerous/argosy/issues/162)) ([3f596a4](https://github.com/Einlanzerous/argosy/commit/3f596a42a2ff6d0a1bddb5b24dfc0c11cf983dda))

## [0.17.0](https://github.com/Einlanzerous/argosy/compare/v0.16.0...v0.17.0) (2026-07-24)


### Features

* **auth:** admin create-account endpoint for Purser provisioning (ARGY-132) ([#161](https://github.com/Einlanzerous/argosy/issues/161)) ([7dc9754](https://github.com/Einlanzerous/argosy/commit/7dc9754780fd6a587c554db630fb8643c33b68e8))
* **web:** move change-password behind a button + modal (ARGY-160) ([#159](https://github.com/Einlanzerous/argosy/issues/159)) ([7aea52d](https://github.com/Einlanzerous/argosy/commit/7aea52d741aecaab33582b55e467e1a866d9301e))

## [0.16.0](https://github.com/Einlanzerous/argosy/compare/v0.15.0...v0.16.0) (2026-07-24)


### Features

* **brand:** swap in flat transparent logos, SVG on web; capitalize app name (ARGY-161) ([#157](https://github.com/Einlanzerous/argosy/issues/157)) ([1c84b44](https://github.com/Einlanzerous/argosy/commit/1c84b4484393753755b86d9e13b09d86b249a435))

## [0.15.0](https://github.com/Einlanzerous/argosy/compare/v0.14.0...v0.15.0) (2026-07-24)


### Features

* **auth:** account identity is email + password; profiles are usernames (ARGY-159) ([#154](https://github.com/Einlanzerous/argosy/issues/154)) ([42e7119](https://github.com/Einlanzerous/argosy/commit/42e71199324b6c612d539d5d15efbcf27285fa34))

## [0.14.0](https://github.com/Einlanzerous/argosy/compare/v0.13.2...v0.14.0) (2026-07-24)


### Features

* **auth:** self-serve change-password endpoint + Settings form (ARGY-156) ([#153](https://github.com/Einlanzerous/argosy/issues/153)) ([d6083e3](https://github.com/Einlanzerous/argosy/commit/d6083e38d8a3e7beda263c34b2e67d864aa0fe37))
* **player:** fold non-preferred languages behind "More options" in track pickers (ARGY-154) ([#151](https://github.com/Einlanzerous/argosy/issues/151)) ([9a511ac](https://github.com/Einlanzerous/argosy/commit/9a511ac7d1485f5b5aeb6d74c723b368ee833942))


### Bug Fixes

* **subtitle:** garbage-collect the extracted VTT cache against live catalog ids (ARGY-155) ([#152](https://github.com/Einlanzerous/argosy/issues/152)) ([2e38444](https://github.com/Einlanzerous/argosy/commit/2e384447dc5123ad1f6f70298fe09a3cf10694f9))
* **subtitle:** prefer embedded tracks over OpenSubtitles and stop searching on every open (ARGY-153) ([#150](https://github.com/Einlanzerous/argosy/issues/150)) ([d48ba89](https://github.com/Einlanzerous/argosy/commit/d48ba89398c19777cdab0fd3f679629ab8a00d3f))
* **web:** keep subtitle/audio picker within viewport on track-heavy files (ARGY-152) ([#148](https://github.com/Einlanzerous/argosy/issues/148)) ([8747bca](https://github.com/Einlanzerous/argosy/commit/8747bca78ab951755150043ae10bec707ca010f1))

## [0.13.2](https://github.com/Einlanzerous/argosy/compare/v0.13.1...v0.13.2) (2026-07-20)


### Bug Fixes

* **web:** align library search with title + inline Filters with kind toggle (ARGY-151) ([#146](https://github.com/Einlanzerous/argosy/issues/146)) ([982ea73](https://github.com/Einlanzerous/argosy/commit/982ea7365cba7e5a4b08fdeb6d4b856ecc2aa5db))

## [0.13.1](https://github.com/Einlanzerous/argosy/compare/v0.13.0...v0.13.1) (2026-07-20)


### Bug Fixes

* **player:** transcode 10-bit HEVC/H.264 instead of remux-copying it (ARGY-150) ([#144](https://github.com/Einlanzerous/argosy/issues/144)) ([21c72ad](https://github.com/Einlanzerous/argosy/commit/21c72ad1b628fe6c63c9723f6e997368a316e730))

## [0.13.0](https://github.com/Einlanzerous/argosy/compare/v0.12.0...v0.13.0) (2026-07-18)


### Features

* **player:** show episode title in now-playing header (ARGY-134) ([#141](https://github.com/Einlanzerous/argosy/issues/141)) ([f09a794](https://github.com/Einlanzerous/argosy/commit/f09a794aa6f8b51a7e78f768fbdbc9256b280f0f))
* **web:** reveal-on-focus poster-card title plate with genre + rating (ARGY-149) ([#143](https://github.com/Einlanzerous/argosy/issues/143)) ([31915b6](https://github.com/Einlanzerous/argosy/commit/31915b622389868bf0324eaca79d128bab2f93d4))

## [0.12.0](https://github.com/Einlanzerous/argosy/compare/v0.11.0...v0.12.0) (2026-07-12)


### Features

* **player:** aggressive client-side buffering for smoother remote playback (ARGY-133) ([#139](https://github.com/Einlanzerous/argosy/issues/139)) ([362c204](https://github.com/Einlanzerous/argosy/commit/362c2047a257711b7994bb5fa69a16d3b522eb56))


### Bug Fixes

* **mobile:** bound every PIN-pairing network step (ARGY-123) ([#138](https://github.com/Einlanzerous/argosy/issues/138)) ([4c7b694](https://github.com/Einlanzerous/argosy/commit/4c7b694380e26f0189fa5a5d35e2993af35df871))

## [0.11.0](https://github.com/Einlanzerous/argosy/compare/v0.10.1...v0.11.0) (2026-07-09)


### Features

* **auth:** PIN-first device onboarding — discover, show a code, approve elsewhere (ARGY-123) ([#137](https://github.com/Einlanzerous/argosy/issues/137)) ([bfb63f7](https://github.com/Einlanzerous/argosy/commit/bfb63f75ba948daa3583654e9c5ae13bb37a6125))
* **mobile:** audio auto-select + active-track marker for dub/sub (ARGY-129) ([#136](https://github.com/Einlanzerous/argosy/issues/136)) ([4936018](https://github.com/Einlanzerous/argosy/commit/493601875811cd6aa616ab9548de4985b01e6f86))
* **player:** web audio-track picker for dub/sub switching (ARGY-128) ([#135](https://github.com/Einlanzerous/argosy/issues/135)) ([c69cfc3](https://github.com/Einlanzerous/argosy/commit/c69cfc3957f446c4cafd1020148d31bb11ed9cb4))
* **transcode:** multi-audio HLS renditions for dub/sub switching (ARGY-127) ([#133](https://github.com/Einlanzerous/argosy/issues/133)) ([7a46045](https://github.com/Einlanzerous/argosy/commit/7a46045d0e7f1ebb2b2e1e215ba0928e4be79333))


### Bug Fixes

* **player:** count down remaining time instead of static total (ARGY-125) ([#132](https://github.com/Einlanzerous/argosy/issues/132)) ([0b70780](https://github.com/Einlanzerous/argosy/commit/0b70780ddd0fd976fcc9f8350662d9149e09d188))

## [0.10.1](https://github.com/Einlanzerous/argosy/compare/v0.10.0...v0.10.1) (2026-07-04)


### Bug Fixes

* **ci:** run check-apple from workspace root (no checkout) (ARGY-88) ([#129](https://github.com/Einlanzerous/argosy/issues/129)) ([5d58847](https://github.com/Einlanzerous/argosy/commit/5d58847739078c74f2915f90a62b57ba1385d90b))
* **mobile:** TV pairing replace-on-first-keystroke + name attempted URL (ARGY-124) ([#131](https://github.com/Einlanzerous/argosy/issues/131)) ([dfef6b0](https://github.com/Einlanzerous/argosy/commit/dfef6b00866833060548d60e07114d91a8d1fedd))

## [0.10.0](https://github.com/Einlanzerous/argosy/compare/v0.9.0...v0.10.0) (2026-07-04)


### Features

* **library:** drop the labels feature (ARGY-110) ([#126](https://github.com/Einlanzerous/argosy/issues/126)) ([490b629](https://github.com/Einlanzerous/argosy/commit/490b6294fde0d427fd8f8daf84b9e8065e9d6845))


### Bug Fixes

* **ci:** correct release-please tag output + gate iOS stub (ARGY-88) ([#128](https://github.com/Einlanzerous/argosy/issues/128)) ([1ae67a7](https://github.com/Einlanzerous/argosy/commit/1ae67a7e674bda439b161d64922b0754185c62ba))

## [0.9.0](https://github.com/Einlanzerous/argosy/compare/v0.8.1...v0.9.0) (2026-07-02)


### Features

* **auth:** in-place device profile switch — re-bind endpoint + Flutter picker (ARGY-85) ([#112](https://github.com/Einlanzerous/argosy/issues/112)) ([637982d](https://github.com/Einlanzerous/argosy/commit/637982d6b4e617616ba5b6fd27b38adfc1e3c6cc))
* **detail:** enlarge series & film hero artwork ~40% (ARGY-116) ([#118](https://github.com/Einlanzerous/argosy/issues/118)) ([bc2183b](https://github.com/Einlanzerous/argosy/commit/bc2183b03211b7d42f3e675a306cfc1cf1a0bd74))
* **detail:** per-episode TMDB ratings on series detail (ARGY-118) ([#125](https://github.com/Einlanzerous/argosy/issues/125)) ([f96400b](https://github.com/Einlanzerous/argosy/commit/f96400b4bec32bf13398baae8bd91701fbccf8a6))
* **detail:** scale mobile detail hero with the viewport (ARGY-116) ([#119](https://github.com/Einlanzerous/argosy/issues/119)) ([048a3d6](https://github.com/Einlanzerous/argosy/commit/048a3d6ebebffd4c706430866c8de4f71d15849f))
* **detail:** surface cast/credits on movie + series detail views (ARGY-113) ([#120](https://github.com/Einlanzerous/argosy/issues/120)) ([174a7cb](https://github.com/Einlanzerous/argosy/commit/174a7cba0aea139dec63ebd2a7f23dfde52a2108))
* **home:** last-played device pill on resume items (ARGY-98) ([#108](https://github.com/Einlanzerous/argosy/issues/108)) ([50b9d23](https://github.com/Einlanzerous/argosy/commit/50b9d2314e02a475048db6bba1503a43a2e25a79))
* **library:** mark episodes/items watched or unwatched (ARGY-109) ([#124](https://github.com/Einlanzerous/argosy/issues/124)) ([b6892da](https://github.com/Einlanzerous/argosy/commit/b6892da04faebd3ddcaf53e9d57c60f534f47b44))
* **player:** caption position presets (Bottom/Raised/Higher) (ARGY-60) ([#110](https://github.com/Einlanzerous/argosy/issues/110)) ([51a4949](https://github.com/Einlanzerous/argosy/commit/51a4949071156570a37095667ff1a3742f6f6319))
* **player:** forgiving seek-bar hit area + drag-to-scrub (ARGY-105) ([#123](https://github.com/Einlanzerous/argosy/issues/123)) ([3e51a5c](https://github.com/Einlanzerous/argosy/commit/3e51a5cf81edc268b33b5de115795611e661ca70))
* **profiles:** account profile management — CRUD + web admin screen (ARGY-65) ([#111](https://github.com/Einlanzerous/argosy/issues/111)) ([b8f02a0](https://github.com/Einlanzerous/argosy/commit/b8f02a018f64f2c49360c8436e013394e9fe8676))
* **search:** people/cast search via TMDB credits ingest + backfill (ARGY-67) ([#109](https://github.com/Einlanzerous/argosy/issues/109)) ([21b7363](https://github.com/Einlanzerous/argosy/commit/21b736327b9e084a276c35aba3f4f3a2aa0a92a6))
* **tv:** Android TV foundation + phone code-pairing (ARGY-51, ARGY-112) ([#105](https://github.com/Einlanzerous/argosy/issues/105)) ([35aaa0c](https://github.com/Einlanzerous/argosy/commit/35aaa0c88d27430ec33f3fbc5cfa2fbc64d40a88))
* **tv:** TVHome/detail/player core loop with D-pad focus (ARGY-51) ([#106](https://github.com/Einlanzerous/argosy/issues/106)) ([87a41e2](https://github.com/Einlanzerous/argosy/commit/87a41e2041fdf726a244679df63b3667da83d227))
* **tv:** TVLibrary/Search/Settings — PR3 completes the Android TV shell (ARGY-51) ([#107](https://github.com/Einlanzerous/argosy/issues/107)) ([cad21f5](https://github.com/Einlanzerous/argosy/commit/cad21f5c963465bd8415e4b437b06fe2ca487263))


### Bug Fixes

* **android:** disable R8 minify for release — fixes launch crash (ARGY-114) ([#113](https://github.com/Einlanzerous/argosy/issues/113)) ([ed215a5](https://github.com/Einlanzerous/argosy/commit/ed215a5491552c0d3ef3ff87d2eadaab7f42d6e2))
* **detail:** make the film hero ~20% taller than the series hero (web) ([#122](https://github.com/Einlanzerous/argosy/issues/122)) ([156705d](https://github.com/Einlanzerous/argosy/commit/156705d8c77ab2cca4bb90d83c8c91178befdf70))
* **detail:** open series on the in-progress season, not always Season 1 (ARGY-117) ([#117](https://github.com/Einlanzerous/argosy/issues/117)) ([c93a4fb](https://github.com/Einlanzerous/argosy/commit/c93a4fb3fc975d0e4ed620f3983068608b8eb582))
* **fleet:** dedup device registrations on re-pair via stable install id (ARGY-99) ([#102](https://github.com/Einlanzerous/argosy/issues/102)) ([5340cb1](https://github.com/Einlanzerous/argosy/commit/5340cb143804e1619edf3d0def675b25808a86cd))
* **mobile:** keep sign-in fields above the keyboard on pairing screen ([#116](https://github.com/Einlanzerous/argosy/issues/116)) ([02932ee](https://github.com/Einlanzerous/argosy/commit/02932ee31afb1b638e2786d555e1835bd4b46fa5))
* **web:** mint opaque install id via getRandomValues, not crypto.randomUUID (ARGY-121) ([#121](https://github.com/Einlanzerous/argosy/issues/121)) ([a521bd8](https://github.com/Einlanzerous/argosy/commit/a521bd826822cbfda90f8924c8b806caf69e567f))

## [0.8.1](https://github.com/Einlanzerous/argosy/compare/v0.8.0...v0.8.1) (2026-06-26)


### Bug Fixes

* **player:** Back to details goes to the title page, not a previous episode (ARGY-108) ([#101](https://github.com/Einlanzerous/argosy/issues/101)) ([4613ad2](https://github.com/Einlanzerous/argosy/commit/4613ad2b6e6fad22b436a841ef7974c5580dd816))
* **player:** recover from reaped transcode session; keepalive while paused (ARGY-107) ([#99](https://github.com/Einlanzerous/argosy/issues/99)) ([0da36f9](https://github.com/Einlanzerous/argosy/commit/0da36f92d4f62106e57443fca06f7bdd5ba3d2da))

## [0.8.0](https://github.com/Einlanzerous/argosy/compare/v0.7.0...v0.8.0) (2026-06-25)


### Features

* **player:** credits-triggered auto-advance + Play Next (web + mobile) (ARGY-90/101) ([#93](https://github.com/Einlanzerous/argosy/issues/93)) ([b5c58d7](https://github.com/Einlanzerous/argosy/commit/b5c58d7901b0096023c8acbd99ee2144aed0bd5e))


### Bug Fixes

* **home:** don't repeat the hero item in the Continue Watching rail (ARGY-97) ([#96](https://github.com/Einlanzerous/argosy/issues/96)) ([f0286c4](https://github.com/Einlanzerous/argosy/commit/f0286c4c8ed2432f709c2894d251be4a56115539))
* **library:** collapse Continue Watching to one entry per series (ARGY-97) ([#95](https://github.com/Einlanzerous/argosy/issues/95)) ([6471f61](https://github.com/Einlanzerous/argosy/commit/6471f611e14f74c4b3123f201320c509a8adb7c9))
* **player:** start fresh playback at position 0, not the live edge (ARGY-103) ([#97](https://github.com/Einlanzerous/argosy/issues/97)) ([21df274](https://github.com/Einlanzerous/argosy/commit/21df274517d03fc89ab9ea04ebc4f529ce0c5496))
* **transcode:** serve HLS playlists uncacheable to prevent stale-304 wedge (ARGY-106) ([#98](https://github.com/Einlanzerous/argosy/issues/98)) ([0810cae](https://github.com/Einlanzerous/argosy/commit/0810cae51505a77fb80b3906876b6304cd980e20))

## [0.7.0](https://github.com/Einlanzerous/argosy/compare/v0.6.0...v0.7.0) (2026-06-25)


### Features

* **mobile:** UI polish from Claude Design — account/Fleet sheet, framed hero, Manifest header (ARGY-92) ([#90](https://github.com/Einlanzerous/argosy/issues/90)) ([037f9e9](https://github.com/Einlanzerous/argosy/commit/037f9e97e363bc57b71da1ccdc8a6ca814a5d5d5))
* **series:** combined-episode files + per-episode TMDB metadata (ARGY-69 / ARGY-58) ([#92](https://github.com/Einlanzerous/argosy/issues/92)) ([28e105e](https://github.com/Einlanzerous/argosy/commit/28e105e5e1ac845a469f21781e8ebfd683ae9428))

## [0.6.0](https://github.com/Einlanzerous/argosy/compare/v0.5.0...v0.6.0) (2026-06-24)


### Features

* series auto-advance — auto-play next episode (web + Android) [ARGY-89 / ARGY-93] ([#86](https://github.com/Einlanzerous/argosy/issues/86)) ([f5c013a](https://github.com/Einlanzerous/argosy/commit/f5c013a0ecca416dabedde0930608bb408a31de0))


### Bug Fixes

* **scanner:** prune media for files that vanished on rescan (ARGY-96) ([#89](https://github.com/Einlanzerous/argosy/issues/89)) ([baf163c](https://github.com/Einlanzerous/argosy/commit/baf163c3af6d08095e4ab8b736e2fdb7da0c9314))
* **transcode:** keep session alive on progress heartbeat (ARGY-94) ([#87](https://github.com/Einlanzerous/argosy/issues/87)) ([4b3cbca](https://github.com/Einlanzerous/argosy/commit/4b3cbca94a26c08ca562f0d21ac839d6d16a2d59))

## [0.5.0](https://github.com/Einlanzerous/argosy/compare/v0.4.0...v0.5.0) (2026-06-22)


### Features

* **mobile:** Beacon SSE live sync for Continue-Watching (ARGY-48) ([#82](https://github.com/Einlanzerous/argosy/issues/82)) ([6d04d01](https://github.com/Einlanzerous/argosy/commit/6d04d0122907cd71d16ef0fc4025b23b1a252f13))
* **mobile:** browse surfaces — Bridge, Library, Search, Detail (ARGY-47) ([#79](https://github.com/Einlanzerous/argosy/issues/79)) ([6a6f6c5](https://github.com/Einlanzerous/argosy/commit/6a6f6c5fe69ec11de38c0fa278a172e0bddbaaea))
* **mobile:** Dart API client from OpenAPI + token storage (ARGY-78) ([#77](https://github.com/Einlanzerous/argosy/issues/77)) ([f6eb01d](https://github.com/Einlanzerous/argosy/commit/f6eb01d05040f36d1dd72ae2ff9120d4c09ca359))
* **mobile:** device auth / pairing flow (ARGY-46) ([#78](https://github.com/Einlanzerous/argosy/issues/78)) ([3771c5f](https://github.com/Einlanzerous/argosy/commit/3771c5f17153de3f1a657483418b3daabdc49bdf))
* **mobile:** Flutter app scaffold + Argosy theme + nav/state (ARGY-45) ([#75](https://github.com/Einlanzerous/argosy/issues/75)) ([0ada177](https://github.com/Einlanzerous/argosy/commit/0ada17766756232d81d00b923e11abc27579d37b))
* **mobile:** PiP, background audio + keep-screen-awake (ARGY-50) ([#84](https://github.com/Einlanzerous/argosy/issues/84)) ([b8c1226](https://github.com/Einlanzerous/argosy/commit/b8c12267536cdb452e086ae81c2e2f5797fbbbb5))
* **mobile:** player screen — transcode, controls, track selection, resume (ARGY-79) ([#80](https://github.com/Einlanzerous/argosy/issues/80)) ([a5dc30e](https://github.com/Einlanzerous/argosy/commit/a5dc30e952f24c725e67ddf16b94de567aa8f531))
* **mobile:** Settings screen — device/user prefs, profile switch (ARGY-80) ([#83](https://github.com/Einlanzerous/argosy/issues/83)) ([0a95b6b](https://github.com/Einlanzerous/argosy/commit/0a95b6b8dcbef3791f2b8e226eac9b09cc81900d))


### Bug Fixes

* **transcode:** keep A/V in sync on resumed remux path (ARGY-84) ([#81](https://github.com/Einlanzerous/argosy/issues/81)) ([e091835](https://github.com/Einlanzerous/argosy/commit/e091835ebf0d9866f1f9a4d79626953a6268b2d8))

## [0.4.0](https://github.com/Einlanzerous/argosy/compare/v0.3.1...v0.4.0) (2026-06-21)


### Features

* **discovery:** data-driven search chips + genre de-dup (ARGY-71) ([#65](https://github.com/Einlanzerous/argosy/issues/65)) ([bfd1759](https://github.com/Einlanzerous/argosy/commit/bfd175993795e9819c1358ec0b6e9ba660e368eb))
* **filters:** faceted browse — genre, rating, watched, year + rating sort ([#63](https://github.com/Einlanzerous/argosy/issues/63)) ([5d823f4](https://github.com/Einlanzerous/argosy/commit/5d823f4a4648c7bb6ccd97eaf01e4b68fe057792))
* **home:** Focused vs Discovery home layout ([#73](https://github.com/Einlanzerous/argosy/issues/73)) ([1578e00](https://github.com/Einlanzerous/argosy/commit/1578e00e02dfcf74f3cc79cab06bb24096c9d2e0))
* **home:** On Deck row + auto genre rows ([#67](https://github.com/Einlanzerous/argosy/issues/67)) ([e5aac83](https://github.com/Einlanzerous/argosy/commit/e5aac83cc7beab73b0bf6e39a785cc049233f639))
* **labels:** user-applied custom labels on films + series ([#74](https://github.com/Einlanzerous/argosy/issues/74)) ([8e8dfe2](https://github.com/Einlanzerous/argosy/commit/8e8dfe27c53923921ebded268edb07e31f793236))
* **libraries:** add/manage media libraries from Settings ([#70](https://github.com/Einlanzerous/argosy/issues/70)) ([0738235](https://github.com/Einlanzerous/argosy/commit/073823526063bfeee9d644e1caf0911237fd2fa6))
* **player:** closed-caption styling controls ([#71](https://github.com/Einlanzerous/argosy/issues/71)) ([bbebf00](https://github.com/Einlanzerous/argosy/commit/bbebf00acfa0959d1bfc4299890fb03cc3e64195))
* **search:** account-wide full-text search over The Manifest ([#61](https://github.com/Einlanzerous/argosy/issues/61)) ([8e877ae](https://github.com/Einlanzerous/argosy/commit/8e877ae6ea983c9d11b9ed4b180f12fe5e114d03))
* **vaults:** user-curated collections of films + series ([#68](https://github.com/Einlanzerous/argosy/issues/68)) ([ed5a054](https://github.com/Einlanzerous/argosy/commit/ed5a05448e15a16d06157ad313f3b6c30779168b))


### Bug Fixes

* **beacon:** preserve http.Flusher through the request-logging wrapper ([#66](https://github.com/Einlanzerous/argosy/issues/66)) ([0dd91b2](https://github.com/Einlanzerous/argosy/commit/0dd91b2503e255f745da7be6127e2b4d37328e76))
* **library:** collapsible filter panel + rating slider ([#69](https://github.com/Einlanzerous/argosy/issues/69)) ([08759ca](https://github.com/Einlanzerous/argosy/commit/08759cab2ec30cc2ed405bf288fec6cddf1dae9a))
* **vaults:** Add-to-Vault menu clipped by hero + button alignment ([#72](https://github.com/Einlanzerous/argosy/issues/72)) ([60cb050](https://github.com/Einlanzerous/argosy/commit/60cb050aa86805a110415a11fb1a8e3852213178))

## [0.3.1](https://github.com/Einlanzerous/argosy/compare/v0.3.0...v0.3.1) (2026-06-21)


### Bug Fixes

* **docker:** pin bun to 1.3.14 in the web build stage ([#58](https://github.com/Einlanzerous/argosy/issues/58)) ([f446f09](https://github.com/Einlanzerous/argosy/commit/f446f097c47e914f4c1e555d39d4567fb6153d26))
* **web:** add *.vue type shim so the Docker build's vue-tsc resolves SFCs ([#60](https://github.com/Einlanzerous/argosy/issues/60)) ([ee83da2](https://github.com/Einlanzerous/argosy/commit/ee83da2e743c8fe6a7c64d0c6d4623614ca31a48))

## [0.3.0](https://github.com/Einlanzerous/argosy/compare/v0.2.0...v0.3.0) (2026-06-21)


### Features

* **artwork:** fetch TMDB backdrops for crisp full-screen heroes ([#53](https://github.com/Einlanzerous/argosy/issues/53)) ([0d35de4](https://github.com/Einlanzerous/argosy/commit/0d35de46deebef20be254699843065c4fa8b3bd1))
* **auth:** enforce admin vs viewer roles (ARGY-38) ([#51](https://github.com/Einlanzerous/argosy/issues/51)) ([52658ae](https://github.com/Einlanzerous/argosy/commit/52658aed8a5e37d0bb9371ecfdcff99cf14c56d7))
* Ballast — transcode cache cleanup worker + stats (ARGY-32) ([#30](https://github.com/Einlanzerous/argosy/issues/30)) ([99becf6](https://github.com/Einlanzerous/argosy/commit/99becf6a0191201abc128227289b7d26ba91786f))
* **beacon:** live play-state push over Postgres LISTEN/NOTIFY → SSE (ARGY-36) ([#48](https://github.com/Einlanzerous/argosy/issues/48)) ([4cfeb51](https://github.com/Einlanzerous/argosy/commit/4cfeb515021ecbdff547c8d91f129f77f663780f))
* **fleet:** Fleet management — role-scoped device list, owner, platform, rename (ARGY-33) ([#46](https://github.com/Einlanzerous/argosy/issues/46)) ([b5e8e94](https://github.com/Einlanzerous/argosy/commit/b5e8e94fdfa05696f9d6d3149d2079168a070d71))
* HLS/CMAF bitrate ladder + web HLS playback (ARGY-28) ([#28](https://github.com/Einlanzerous/argosy/issues/28)) ([3a3f19a](https://github.com/Einlanzerous/argosy/commit/3a3f19a937f0db8ae24f07f8cb1f00324ce6daa3))
* **prefs:** per-device playback preferences (ARGY-37) ([#50](https://github.com/Einlanzerous/argosy/issues/50)) ([2c4f740](https://github.com/Einlanzerous/argosy/commit/2c4f7407aa771bbc9d80a92a34ec153c54851ceb))
* **presence:** live playback session model (ARGY-34) ([#47](https://github.com/Einlanzerous/argosy/issues/47)) ([06fee91](https://github.com/Einlanzerous/argosy/commit/06fee91b022881c66eb190042bcddaf80a71522c))
* **resume:** live cross-device resume sync via Beacon (ARGY-35) ([#49](https://github.com/Einlanzerous/argosy/issues/49)) ([736ff0d](https://github.com/Einlanzerous/argosy/commit/736ff0d01b29acf6cad1f519c179035b654e0d02))
* series detail — episode runtime + progress, series resume, even pill spacing ([#32](https://github.com/Einlanzerous/argosy/issues/32)) ([12cdda9](https://github.com/Einlanzerous/argosy/commit/12cdda98fc88595120fdb24318ef7932b56ad568))
* **subtitles:** embedded text + OpenSubtitles → WebVTT (ARGY-31) ([#35](https://github.com/Einlanzerous/argosy/issues/35)) ([c93cbef](https://github.com/Einlanzerous/argosy/commit/c93cbefe024ad55137dcb6bce6ad975af6771dfe))
* transcode decision engine — direct play → remux → transcode (ARGY-29) ([#29](https://github.com/Einlanzerous/argosy/issues/29)) ([8631d6c](https://github.com/Einlanzerous/argosy/commit/8631d6ccff84c6ad07c3bb31b6de60566e338250))
* transcode session orchestration — The Helm (ARGY-27) ([#26](https://github.com/Einlanzerous/argosy/issues/26)) ([e0a53dd](https://github.com/Einlanzerous/argosy/commit/e0a53ddadc031e23707d3b378376e27d507b8daf))
* **transcode:** HEVC output + per-client codec negotiation / true 4K (ARGY-62) ([#42](https://github.com/Einlanzerous/argosy/issues/42)) ([7326154](https://github.com/Einlanzerous/argosy/commit/73261545d07e100a84e13ce2fd874705c2951c3d))
* **transcode:** QSV hardware encode + software fallback (ARGY-30) ([#41](https://github.com/Einlanzerous/argosy/issues/41)) ([ef2b039](https://github.com/Einlanzerous/argosy/commit/ef2b039c90c4f0308af0d3291c04cbeb5faf5c85))
* **transcode:** VAAPI + NVENC encoder backends (ARGY-61) ([#43](https://github.com/Einlanzerous/argosy/issues/43)) ([e6c5437](https://github.com/Einlanzerous/argosy/commit/e6c5437a19c69c28e6204551fd479df876d2e75c))
* **web:** detail-page back button + resume/start-over ([#54](https://github.com/Einlanzerous/argosy/issues/54)) ([82619f9](https://github.com/Einlanzerous/argosy/commit/82619f96af1b3e41a4f6e63cb7734c557cb9ae82))
* **web:** drop the Shows rail from the home page ([#40](https://github.com/Einlanzerous/argosy/issues/40)) ([3685808](https://github.com/Einlanzerous/argosy/commit/368580846544be0e64225feb0247905aae312bd9))
* **web:** Newly Arrived includes series, not just films ([#44](https://github.com/Einlanzerous/argosy/issues/44)) ([bb44e82](https://github.com/Einlanzerous/argosy/commit/bb44e82022f53501b198483cf9af2afd572326bf))
* **web:** redesign series episode rows (name + runtime, progress line) ([#34](https://github.com/Einlanzerous/argosy/issues/34)) ([fff6f77](https://github.com/Einlanzerous/argosy/commit/fff6f770cc041866cbd996324fdc293223d147c0))


### Bug Fixes

* **fleet:** consistent device actions, green "this device" tag, rename/retire modals ([#52](https://github.com/Einlanzerous/argosy/issues/52)) ([31795b9](https://github.com/Einlanzerous/argosy/commit/31795b9b4ac8cf77c2c116fd9d3770613a761ec8))
* **web:** CC active outline + robust far-left "Playing on" placement ([#55](https://github.com/Einlanzerous/argosy/issues/55)) ([27b5bdc](https://github.com/Einlanzerous/argosy/commit/27b5bdc0d2c2411953c1bd59ff233328d3e8b1f3))
* **web:** correct player duration/seek, bigger controls, quality badge, humanize episode titles ([#31](https://github.com/Einlanzerous/argosy/issues/31)) ([a16ad23](https://github.com/Einlanzerous/argosy/commit/a16ad23dbd56a288758623b140ccfe30ef285b73))
* **web:** don't log out on transient auth-check failures ([#36](https://github.com/Einlanzerous/argosy/issues/36)) ([bc9a835](https://github.com/Einlanzerous/argosy/commit/bc9a835ae99dd8d517ba2ff6b03e45e65a5a1ea7))
* **web:** poster corner bleed + unified translucent brand pill ([#39](https://github.com/Einlanzerous/argosy/issues/39)) ([f761aa7](https://github.com/Einlanzerous/argosy/commit/f761aa78da5c055ad6ad5e0a7e45ca34e9230839))
* **web:** proxy /artwork in the vite dev server ([#38](https://github.com/Einlanzerous/argosy/issues/38)) ([c2dc495](https://github.com/Einlanzerous/argosy/commit/c2dc49585e2b5fbf14557519055e7fffe67413c3))
* **web:** Resume jumps straight in; only plain Play asks ([#33](https://github.com/Einlanzerous/argosy/issues/33)) ([e5a4d4b](https://github.com/Einlanzerous/argosy/commit/e5a4d4b37063df67d700a699e890f9df0cc16262))

## [0.2.0](https://github.com/Einlanzerous/argosy/compare/v0.1.0...v0.2.0) (2026-06-19)


### Features

* direct-play capability detection (ARGY-22) ([#24](https://github.com/Einlanzerous/argosy/issues/24)) ([1669a12](https://github.com/Einlanzerous/argosy/commit/1669a12c5be22c096f05d4003b75835c1bcbc94c))
* film/series classification + season/episode grouping (ARGY-17) ([#12](https://github.com/Einlanzerous/argosy/issues/12)) ([5e0d50b](https://github.com/Einlanzerous/argosy/commit/5e0d50bc0a9f392bdeadacc1c006154974428ff3))
* HTTP range-request media streaming — direct play (ARGY-21) ([#21](https://github.com/Einlanzerous/argosy/issues/21)) ([5a05bf1](https://github.com/Einlanzerous/argosy/commit/5a05bf1adb35ffb57cab4bea68e98e713822aa1c))
* library browse API — The Manifest (ARGY-20) ([#15](https://github.com/Einlanzerous/argosy/issues/15)) ([e330c2e](https://github.com/Einlanzerous/argosy/commit/e330c2e82bfc9bcf546086d99e07aae5977b9680))
* media scan foundation + ffprobe extraction (ARGY-16) ([#10](https://github.com/Einlanzerous/argosy/issues/10)) ([e4ca552](https://github.com/Einlanzerous/argosy/commit/e4ca552b1e1892a1c13c2fa9f452d892c2453cac))
* media tags + series/film taxonomy — anime as label (ARGY-54) ([#16](https://github.com/Einlanzerous/argosy/issues/16)) ([f7a1a04](https://github.com/Einlanzerous/argosy/commit/f7a1a0429340c518e4857bb718ab475f7f402eae))
* NFO/sidecar + local artwork overrides (ARGY-19) ([#14](https://github.com/Einlanzerous/argosy/issues/14)) ([252f0a0](https://github.com/Einlanzerous/argosy/commit/252f0a0d9cb72e26e926460b6b6a12500700dd53))
* periodic scan scheduler + scan status/trigger API (ARGY-15) ([#17](https://github.com/Einlanzerous/argosy/issues/17)) ([f7256a5](https://github.com/Einlanzerous/argosy/commit/f7256a563709d3bd8251565b86f729941c822f8a))
* play-state heartbeat + continue-watching; fix nested show naming (ARGY-24, ARGY-25) ([#22](https://github.com/Einlanzerous/argosy/issues/22)) ([00b507b](https://github.com/Einlanzerous/argosy/commit/00b507b6fd2f16a5093e6b2aad729db3111b6141))
* TMDB metadata matcher + artwork (ARGY-18) ([#13](https://github.com/Einlanzerous/argosy/issues/13)) ([0609439](https://github.com/Einlanzerous/argosy/commit/060943933611123ad50af179c103a27a7f917519))
* **web:** implement Argosy SPA from the Claude Design composition ([#18](https://github.com/Einlanzerous/argosy/issues/18)) ([481cedd](https://github.com/Einlanzerous/argosy/commit/481cedda87d3461bce480418027f5ffc63528a7c))
* **web:** real web player — direct play, heartbeat, resume, continue rail (ARGY-23) ([#23](https://github.com/Einlanzerous/argosy/issues/23)) ([59b394b](https://github.com/Einlanzerous/argosy/commit/59b394bb596f39fd2689e358189678fe94e1aff0))
* **web:** sleeker v2 chrome — floating top bar, cinematic home, search overlay ([#19](https://github.com/Einlanzerous/argosy/issues/19)) ([a550a2e](https://github.com/Einlanzerous/argosy/commit/a550a2e0231a3be627a88ad6427b5571557a3cb0))


### Bug Fixes

* JSON 404 for unknown /api paths; collapse Movies/Shows into Library (ARGY-55) ([#25](https://github.com/Einlanzerous/argosy/issues/25)) ([481194d](https://github.com/Einlanzerous/argosy/commit/481194d8b9be8823bfb266a376c7478a2ffc39c0))

## 0.1.0 (2026-06-18)


### Features

* account login + per-device tokens (ARGY-12) ([#7](https://github.com/Einlanzerous/argosy/issues/7)) ([8715c95](https://github.com/Einlanzerous/argosy/commit/8715c950713d38bc8ca2b82cafa21e964ddd4e3b))
* add PostgreSQL schema, migrations, and DB wiring (ARGY-11) ([#4](https://github.com/Einlanzerous/argosy/issues/4)) ([8962595](https://github.com/Einlanzerous/argosy/commit/8962595601593712a8cf597ce4634b6d4aa1d866))
* OpenAPI spec + codegen pipeline (ARGY-13) ([#6](https://github.com/Einlanzerous/argosy/issues/6)) ([09d81b2](https://github.com/Einlanzerous/argosy/commit/09d81b2492937fb3f8c8b38665e448dcbd2f1f2d))
